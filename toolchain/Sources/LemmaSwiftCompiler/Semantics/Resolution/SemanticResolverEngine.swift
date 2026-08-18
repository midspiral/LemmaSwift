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

  init(rawBundle: RawExtractionBundle, defaultModuleName: String?) {
    let sink = DiagnosticSink()
    let types = SemanticTypeResolver(sink: sink)
    let callables = CallableTable()
    let expressions = ExpressionResolver(sink: sink, types: types, callables: callables)
    self.rawBundle = rawBundle
    self.defaultModuleName = defaultModuleName
    self.sink = sink
    self.callables = callables
    self.signatureResolver = FunctionSignatureResolver(sink: sink, types: types)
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
    return SemanticResolutionResult(
      module: TypedModule(name: moduleName, sourceFiles: sourceFiles, functions: functions),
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
