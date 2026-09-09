struct SemanticResolverEngine {
  let rawBundle: RawExtractionBundle
  let sink: DiagnosticSink
  private let defaultModuleName: String?
  private let bindings: CompilerBindingIndex
  private let signatures: FunctionSignatureResolver
  private let functions: FunctionResolver
  private let callables: CallableTable
  private let nominals: NominalTable
  private let structs: StructDeclarationResolver
  private let enums: EnumDeclarationResolver

  init(
    rawBundle: RawExtractionBundle, defaultModuleName: String?,
    textProfile: VerificationTextProfile
  ) {
    let sink = DiagnosticSink()
    let nominals = NominalTable()
    let bindings = CompilerBindingIndex(in: rawBundle)
    let types = SemanticTypeResolver(
      sink: sink, nominals: nominals, bindings: bindings, textProfile: textProfile,
      boundary: HashableBoundary(bundle: rawBundle))
    let callables = CallableTable()
    let expressions = ExpressionResolver(
      sink: sink, types: types, callables: callables, nominals: nominals,
      bindings: bindings, textProfile: textProfile)
    self.rawBundle = rawBundle
    self.defaultModuleName = defaultModuleName
    self.sink = sink
    self.bindings = bindings
    self.callables = callables
    self.nominals = nominals
    structs = StructDeclarationResolver(types: types)
    enums = EnumDeclarationResolver(sink: sink, types: types)
    signatures = FunctionSignatureResolver(sink: sink, nominals: nominals, types: types)
    functions = FunctionResolver(
      sink: sink, statements: StatementResolver(sink: sink, types: types, expressions: expressions),
      contracts: ContractResolver(sink: sink, types: types, expressions: expressions))
  }

  func resolve() -> SemanticResolutionResult {
    validateInput()
    sink.adopt(rawBundle.files.flatMap(\.diagnostics))
    GenericDeclarationBoundaries.diagnose(in: rawBundle, sink: sink)
    let moduleName = resolveModuleName()
    let reachable = VerificationReachability(rawBundle: rawBundle).filteredBundle()
    let declarations = reachable.files.flatMap(\.declarations)
    let witnesses = rawBundle.files.flatMap(\.declarations)
    nominals.register(NominalDeclarationStubs.make(
      from: declarations, witnesses: witnesses, bindings: bindings))
    nominals.register(
      structs.resolve(in: declarations, witnesses: witnesses)
        + enums.resolve(in: declarations, witnesses: witnesses))
    let resolvedSignatures = signatures.predeclareSelectedFunctions(
      in: reachable, ownerIssues: CallableOwnerRules.issues(in: rawBundle))
    callables.register(resolvedSignatures.map(Callable.init))

    let duplicateIDs = Set(Dictionary(grouping: resolvedSignatures, by: { $0.declaration.symbolID })
      .filter { $0.value.count > 1 }.keys)
    for id in duplicateIDs.sorted() {
      let duplicates = resolvedSignatures.filter { $0.declaration.symbolID == id }
      sink.diagnostic(
        code: "semantic.duplicate-symbol",
        message: "Selected declarations share the stable symbol ID '\(id)'.",
        span: duplicates.dropFirst().first?.declaration.span)
    }
    let typedFunctions = resolvedSignatures.compactMap {
      duplicateIDs.contains($0.declaration.symbolID) ? nil : functions.resolve($0)
    }
    let diagnostics = sink.sorted()
    guard !diagnostics.contains(where: { $0.severity == .error }) else {
      return SemanticResolutionResult(module: nil, diagnostics: diagnostics)
    }
    let files = rawBundle.files.map {
      TypedSourceFile(sourcePath: $0.sourcePath, sourceHash: $0.sourceHash)
    }
    let datatypes = nominals.all.map(TypedDatatype.init)
    return SemanticResolutionResult(
      module: TypedModule(
        name: moduleName, sourceFiles: files,
        declarations: sourceOrderedDeclarations(
          datatypes: datatypes, functions: typedFunctions, sourceFiles: files)),
      diagnostics: diagnostics)
  }

  private func validateInput() {
    if rawBundle.schemaVersion != RawSourceFile.schemaVersion {
      sink.diagnostic(
        code: "semantic.unsupported-raw-schema",
        message: "Raw IR schema v\(rawBundle.schemaVersion) is unsupported; expected "
          + "v\(RawSourceFile.schemaVersion).", span: nil)
    }
    for file in rawBundle.files {
      if file.schemaVersion != RawSourceFile.schemaVersion {
        sink.diagnostic(
          code: "semantic.unsupported-raw-file-schema",
          message: "Raw source '\(file.sourcePath)' uses schema v\(file.schemaVersion); expected "
            + "v\(RawSourceFile.schemaVersion).", span: nil)
      }
      if file.compilerBindings == nil && !file.declarations.isEmpty {
        sink.diagnostic(
          code: "semantic.compiler-bindings-unavailable",
          message: "Raw source '\(file.sourcePath)' has no SourceKit bindings; run semantic "
            + "resolution through the compiler-backed extract stage.",
          span: file.declarations.first?.span)
      }
    }
  }

  private func resolveModuleName() -> String {
    let names = Set(rawBundle.files.compactMap(\.moduleName))
    if names.count > 1 {
      sink.diagnostic(
        code: "semantic.mixed-modules",
        message: "A semantic compilation accepts one module at a time; found "
          + "\(names.sorted().joined(separator: ", ")).", span: nil)
    }
    return defaultModuleName ?? names.sorted().first ?? "Main"
  }
}

private extension Callable {
  init(_ signature: ResolvedFunctionSignature) {
    let declaration = signature.declaration
    self.init(
      symbolID: declaration.symbolID, qualifiedName: declaration.qualifiedName,
      declarationKind: declaration.kind, genericParameters: signature.genericParameters,
      parameters: signature.parameters, returnType: signature.returnType,
      classification: declaration.selection == .external ? .trustedExternal : .verifiedPure)
  }
}

private extension TypedDatatype {
  init(_ nominal: NominalType) {
    self.init(
      symbolID: nominal.symbolID, qualifiedName: nominal.qualifiedName, fields: nominal.fields,
      enumCases: nominal.enumCases, rawType: nominal.rawType, span: nominal.span)
  }
}
