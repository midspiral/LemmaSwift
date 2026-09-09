struct SemanticResolverEngine {
  let rawBundle: RawExtractionBundle
  private let defaultModuleName: String?
  let sink: DiagnosticSink
  private let bindings: CompilerBindingIndex
  private let signatureResolver: FunctionSignatureResolver
  private let functionResolver: FunctionResolver
  private let callables: CallableTable
  private let nominals: NominalTable
  private let structDeclarations: StructDeclarationResolver
  private let enumDeclarations: EnumDeclarationResolver

  init(
    rawBundle: RawExtractionBundle,
    defaultModuleName: String?,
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
      bindings: bindings,
      textProfile: textProfile)
    self.rawBundle = rawBundle
    self.defaultModuleName = defaultModuleName
    self.sink = sink
    self.bindings = bindings
    self.callables = callables
    self.nominals = nominals
    self.structDeclarations = StructDeclarationResolver(types: types)
    self.enumDeclarations = EnumDeclarationResolver(sink: sink, types: types)
    self.signatureResolver = FunctionSignatureResolver(sink: sink, nominals: nominals, types: types)
    self.functionResolver = FunctionResolver(
      sink: sink,
      statements: StatementResolver(sink: sink, types: types, expressions: expressions),
      contracts: ContractResolver(sink: sink, types: types, expressions: expressions)
    )
  }

  func resolve() -> SemanticResolutionResult {
    validateBundleSchema()
    validateCompilerBindings()
    appendRawDiagnostics()
    GenericDeclarationBoundaries.diagnose(in: rawBundle, sink: sink)
    let moduleName = resolveModuleName()
    let verificationBundle = VerificationReachability(rawBundle: rawBundle).filteredBundle()
    let declarations = verificationBundle.files.flatMap(\.declarations)
    // Equality witnesses need not be reachable, so scan the whole module.
    let witnesses = rawBundle.files.flatMap(\.declarations)
    // Predeclare names so recursive containers can resolve before their fields do.
    nominals.register(
      NominalDeclarationStubs.make(
        from: declarations, witnesses: witnesses, bindings: bindings))
    nominals.register(
      structDeclarations.resolve(in: declarations, witnesses: witnesses)
        + enumDeclarations.resolve(in: declarations, witnesses: witnesses)
    )
    let signatures = signatureResolver.predeclareSelectedFunctions(
      in: verificationBundle,
      ownerIssues: CallableOwnerRules.issues(in: rawBundle)
    )
    callables.register(
      signatures.map {
        Callable(
          symbolID: $0.declaration.symbolID,
          qualifiedName: $0.declaration.qualifiedName,
          declarationKind: $0.declaration.kind,
          genericParameters: $0.genericParameters,
          parameters: $0.parameters,
          returnType: $0.returnType,
          classification: $0.declaration.selection == .external
            ? .trustedExternal : .verifiedPure
        )
      }
    )
    let duplicateIDs = Set(
      signatures.map(\.declaration.symbolID).filter { id in
        signatures.filter { $0.declaration.symbolID == id }.count > 1
      }
    )
    for symbolID in duplicateIDs.sorted() {
      let duplicate = signatures.filter { $0.declaration.symbolID == symbolID }
      sink.diagnostic(
        code: "semantic.duplicate-symbol",
        message: "Selected declarations share the stable symbol ID '\(symbolID)'.",
        span: duplicate.dropFirst().first?.declaration.span
      )
    }

    var functions: [TypedFunction] = []
    for signature in signatures
    where !duplicateIDs.contains(signature.declaration.symbolID) {
      if let function = functionResolver.resolve(signature) {
        functions.append(function)
      }
    }

    let orderedDiagnostics = sink.sorted()
    guard !orderedDiagnostics.contains(where: { $0.severity == .error }) else {
      return SemanticResolutionResult(module: nil, diagnostics: orderedDiagnostics)
    }

    let sourceFiles = rawBundle.files.map {
      TypedSourceFile(sourcePath: $0.sourcePath, sourceHash: $0.sourceHash)
    }
    let datatypes = nominals.all.map {
      TypedDatatype(
        symbolID: $0.symbolID,
        qualifiedName: $0.qualifiedName,
        fields: $0.fields,
        enumCases: $0.enumCases,
        rawType: $0.rawType,
        span: $0.span
      )
    }
    return SemanticResolutionResult(
      module: TypedModule(
        name: moduleName,
        sourceFiles: sourceFiles,
        declarations: sourceOrderedDeclarations(
          datatypes: datatypes,
          functions: functions,
          sourceFiles: sourceFiles
        )
      ),
      diagnostics: orderedDiagnostics
    )
  }

  private func appendRawDiagnostics() {
    sink.adopt(rawBundle.files.flatMap(\.diagnostics))
  }

  private func resolveModuleName() -> String {
    let names = Set(rawBundle.files.compactMap(\.moduleName))
    if names.count > 1 {
      sink.diagnostic(
        code: "semantic.mixed-modules",
        message:
          "A semantic compilation accepts one module at a time; found \(names.sorted().joined(separator: ", ")).",
        span: nil
      )
    }
    return Self.preferredModuleName(in: rawBundle, defaultModuleName: defaultModuleName)
  }

  private static func preferredModuleName(
    in rawBundle: RawExtractionBundle,
    defaultModuleName: String?
  ) -> String {
    if let defaultModuleName { return defaultModuleName }
    return Set(rawBundle.files.compactMap(\.moduleName)).sorted().first ?? "Main"
  }

  private func validateBundleSchema() {
    if rawBundle.schemaVersion != RawSourceFile.schemaVersion {
      sink.diagnostic(
        code: "semantic.unsupported-raw-schema",
        message: "Raw IR schema v\(rawBundle.schemaVersion) is unsupported; "
          + "expected v\(RawSourceFile.schemaVersion).",
        span: nil)
    }
    for file in rawBundle.files where file.schemaVersion != RawSourceFile.schemaVersion {
      sink.diagnostic(
        code: "semantic.unsupported-raw-file-schema",
        message: "Raw source '\(file.sourcePath)' uses schema v\(file.schemaVersion); "
          + "expected v\(RawSourceFile.schemaVersion).",
        span: nil)
    }
  }

  private func validateCompilerBindings() {
    for file in rawBundle.files where file.compilerBindings == nil && !file.declarations.isEmpty {
      sink.diagnostic(
        code: "semantic.compiler-bindings-unavailable",
        message: "Raw source '\(file.sourcePath)' has no SourceKit bindings; run semantic "
          + "resolution through the compiler-backed extract stage.",
        span: file.declarations.first?.span)
    }
  }
}
