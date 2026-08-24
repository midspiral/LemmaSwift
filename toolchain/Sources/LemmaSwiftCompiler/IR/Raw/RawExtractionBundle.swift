// The output of the `extract` stage: one raw file per parsed source, gathered into the
// bundle the CLI serialises to JSON. `schemaVersion` pins that on-disk format, so it is
// stored explicitly rather than inferred by readers.

/// Every extracted source file from one run.
public struct RawExtractionBundle: Codable, Equatable, Sendable {
  public let schemaVersion: Int
  public let files: [RawSourceFile]

  public init(files: [RawSourceFile]) {
    schemaVersion = RawSourceFile.schemaVersion
    self.files = files
  }
}

/// One extracted source file, stamped with the versions and content hash a consumer
/// needs to decide whether downstream artefacts are still current.
public struct RawSourceFile: Codable, Equatable, Sendable {
  /// v6 carries function bodies lowered to the structured statement tree (the token stream is no
  /// longer re-parsed by the resolver) and records the self-assignment shape of initializer
  /// bodies (so the resolver can admit hand-written memberwise initializers).
  public static let schemaVersion = 6

  public let schemaVersion: Int
  public let generatorVersion: String
  public let specificationLanguageVersion: String
  public let moduleName: String?
  public let sourcePath: String
  public let sourceHash: String
  public let imports: [RawImport]
  public let declarations: [RawDeclaration]
  public let diagnostics: [CompilerDiagnostic]

  public init(
    generatorVersion: String,
    specificationLanguageVersion: String,
    moduleName: String?,
    sourcePath: String,
    sourceHash: String,
    imports: [RawImport],
    declarations: [RawDeclaration],
    diagnostics: [CompilerDiagnostic]
  ) {
    schemaVersion = Self.schemaVersion
    self.generatorVersion = generatorVersion
    self.specificationLanguageVersion = specificationLanguageVersion
    self.moduleName = moduleName
    self.sourcePath = sourcePath
    self.sourceHash = sourceHash
    self.imports = imports
    self.declarations = declarations
    self.diagnostics = diagnostics
  }

  public var hasErrors: Bool {
    diagnostics.contains { $0.severity == .error }
  }
}

public struct RawImport: Codable, Equatable, Sendable {
  public let path: String
  public let span: SourceSpan

  public init(path: String, span: SourceSpan) {
    self.path = path
    self.span = span
  }
}
