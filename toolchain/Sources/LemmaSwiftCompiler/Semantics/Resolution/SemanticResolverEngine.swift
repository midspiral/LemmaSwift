// Drives the resolve stage end to end: check the bundle's schema, settle on a module name,
// predeclare every selected function, then resolve the survivors into Typed IR.
// It owns the diagnostic sink that all the collaborators below it append into.

struct SemanticResolverEngine {
  private let rawBundle: RawExtractionBundle
  private let defaultModuleName: String?
  private let sink: DiagnosticSink
  private let signatureResolver: FunctionSignatureResolver
  private let functionResolver: FunctionResolver
  private let callables: CallableTable
  private let nominals: NominalTable
  private let types: SemanticTypeResolver

  init(rawBundle: RawExtractionBundle, defaultModuleName: String?) {
    let sink = DiagnosticSink()
    let nominals = NominalTable()
    let types = SemanticTypeResolver(sink: sink, nominals: nominals)
    let callables = CallableTable()
    let expressions = ExpressionResolver(
      sink: sink, types: types, callables: callables, nominals: nominals)
    self.rawBundle = rawBundle
    self.defaultModuleName = defaultModuleName
    self.sink = sink
    self.callables = callables
    self.nominals = nominals
    self.types = types
    self.signatureResolver = FunctionSignatureResolver(sink: sink, nominals: nominals, types: types)
    self.functionResolver = FunctionResolver(
      sink: sink,
      statements: StatementResolver(sink: sink, types: types, expressions: expressions),
      contracts: ContractResolver(sink: sink, types: types, expressions: expressions)
    )
  }

  func resolve() -> SemanticResolutionResult {
    validateBundleSchema()
    appendRawDiagnostics()
    let moduleName = resolveModuleName()
    // Names are predeclared before their fields resolve: `State` may contain `[Item]`, and a
    // recursive container such as `[Node]` is a valid Swift value type even though neither type
    // can be completed if name lookup waits for the other's fields.
    nominals.register(nominalStubs(in: rawBundle))
    // Completed user-defined types are registered before signatures, because a signature may
    // name one and field access needs the finished shape.
    nominals.register(nominalTypes(in: rawBundle))
    let signatures = signatureResolver.predeclareSelectedFunctions(in: rawBundle)
    // Registered before any body is resolved, so a function may call one declared later in the
    // file — declaration order in Swift does not constrain call order.
    callables.register(
      signatures.map {
        Callable(
          symbolID: $0.declaration.symbolID,
          qualifiedName: $0.declaration.qualifiedName,
          parameters: $0.parameters,
          returnType: $0.returnType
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
    for signature in signatures.sorted(by: Self.signatureOrder) where !duplicateIDs.contains(signature.declaration.symbolID) {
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
        span: $0.fields[0].span
      )
    }
    return SemanticResolutionResult(
      module: TypedModule(
        name: moduleName,
        sourceFiles: sourceFiles,
        datatypes: datatypes,
        functions: functions
      ),
      diagnostics: orderedDiagnostics
    )
  }

  private func validateBundleSchema() {
    guard rawBundle.schemaVersion == RawSourceFile.schemaVersion else {
      sink.diagnostic(
        code: "semantic.unsupported-raw-schema",
        message: "Raw IR schema v\(rawBundle.schemaVersion) is unsupported; expected v\(RawSourceFile.schemaVersion).",
        span: nil
      )
      return
    }
    for file in rawBundle.files where file.schemaVersion != RawSourceFile.schemaVersion {
      sink.diagnostic(
        code: "semantic.unsupported-raw-file-schema",
        message: "Raw source '\(file.sourcePath)' uses schema v\(file.schemaVersion); expected v\(RawSourceFile.schemaVersion).",
        span: nil
      )
    }
  }

  private func appendRawDiagnostics() {
    sink.adopt(rawBundle.files.flatMap(\.diagnostics))
  }

  /// An explicit default module name always wins; otherwise the alphabetically first name
  /// found is used, which keeps the choice stable across file orderings.
  private func resolveModuleName() -> String {
    let names = Set(rawBundle.files.compactMap(\.moduleName))
    if names.count > 1 {
      sink.diagnostic(
        code: "semantic.mixed-modules",
        message: "A semantic compilation accepts one module at a time; found \(names.sorted().joined(separator: ", ")).",
        span: nil
      )
    }
    if let defaultModuleName { return defaultModuleName }
    return names.sorted().first ?? "Main"
  }

  private static func signatureOrder(
    _ left: ResolvedFunctionSignature,
    _ right: ResolvedFunctionSignature
  ) -> Bool {
    left.declaration.symbolID == right.declaration.symbolID
      ? left.file.sourcePath < right.file.sourcePath
      : left.declaration.symbolID < right.declaration.symbolID
  }
}


// MARK: - User-defined types

extension SemanticResolverEngine {
  /// Names only. Field types are resolved in the second pass below.
  fileprivate func nominalStubs(in bundle: RawExtractionBundle) -> [NominalType] {
    let declarations = bundle.files.flatMap(\.declarations)
    return declarations.filter { $0.kind == .structure }.map { structure in
      NominalType(
        symbolID: structure.symbolID,
        qualifiedName: structure.qualifiedName,
        fields: [],
        isComplete: false,
        hasUserDefinedInitializer: hasUserDefinedInitializer(
          for: structure, declarations: declarations),
        declaresCustomEquality: declarations.contains {
          $0.qualifiedName == structure.qualifiedName + ".=="
        }
      )
    }
  }

  /// Structs, paired with the stored properties declared inside them. The frontend collects a
  /// stored property as its own declaration named `Type.field`, so a struct's fields are the
  /// properties whose qualified name is the struct's plus one component.
  ///
  /// A field whose type the subset does not admit — or which was written without an annotation,
  /// since there is no type checker here to infer one — drops the whole type rather than
  /// producing a datatype missing a field a body could still mention.
  fileprivate func nominalTypes(in bundle: RawExtractionBundle) -> [NominalType] {
    let declarations = bundle.files.flatMap(\.declarations)
    let structures = declarations.filter { $0.kind == .structure }
    let properties = declarations.filter { $0.kind == .storedProperty }

    return structures.compactMap { structure in
      let owned = properties.filter { $0.qualifiedName.hasPrefix(structure.qualifiedName + ".") }
      var fields: [TypedParameter] = []
      for property in owned.sorted(by: { $0.span.start.utf8Offset < $1.span.start.utf8Offset }) {
        guard let rawType = property.callableSignature?.returnType,
          let type = types.resolveType(rawType, span: property.span)
        else { return nil }
        let name = String(property.qualifiedName.dropFirst(structure.qualifiedName.count + 1))
        fields.append(
          TypedParameter(externalName: name, localName: name, type: type, span: property.span)
        )
      }
      guard !fields.isEmpty else { return nil }
      return NominalType(
        symbolID: structure.symbolID,
        qualifiedName: structure.qualifiedName,
        fields: fields,
        isComplete: true,
        hasUserDefinedInitializer: hasUserDefinedInitializer(
          for: structure, declarations: declarations),
        declaresCustomEquality: declarations.contains {
          $0.qualifiedName == structure.qualifiedName + ".=="
        }
      )
    }
  }

  /// Initializers declared in the primary struct name that struct as their parent. Initializers
  /// declared in an extension name the extension as parent but retain the same qualified
  /// `Type.init` spelling, so both forms must suppress structural construction.
  private func hasUserDefinedInitializer(
    for structure: RawDeclaration,
    declarations: [RawDeclaration]
  ) -> Bool {
    declarations.contains {
      $0.kind == .initializer
        && ($0.parentSymbolID == structure.symbolID
          || $0.qualifiedName == structure.qualifiedName + ".init")
    }
  }
}
