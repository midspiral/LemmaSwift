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
  /// v8 adds the conditional expression `condition ? thenValue : elseValue` to lowered bodies
  /// and to the specification dialect, and carries explicit enum-case raw-value expressions.
  /// v9 records whether unexpanded syntax could generate declarations or replace a body.
  /// v10 adds set/dictionary types and subscript-assignment statements.
  /// v11 carries SourceKit declaration identities and reference targets.
  /// v12 adds compiler-inferred expression and variable types.
  public static let schemaVersion = 12

  public let schemaVersion: Int
  public let generatorVersion: String
  public let specificationLanguageVersion: String
  public let moduleName: String?
  public let sourcePath: String
  public let sourceHash: String
  /// True when syntax-only extraction saw an attribute or freestanding declaration macro.
  /// Attribute roles require compiler expansion to classify, so every attribute is conservative
  /// evidence that a peer, member, extension, accessor, or body macro may change Swift semantics.
  public let hasPotentialDeclarationMacros: Bool
  public let imports: [RawImport]
  public let declarations: [RawDeclaration]
  /// Nil means this file came from syntax-only extraction and cannot be semantically resolved.
  public let compilerBindings: RawCompilerBindings?
  public let diagnostics: [CompilerDiagnostic]

  public init(
    generatorVersion: String,
    specificationLanguageVersion: String,
    moduleName: String?,
    sourcePath: String,
    sourceHash: String,
    hasPotentialDeclarationMacros: Bool = false,
    imports: [RawImport],
    declarations: [RawDeclaration],
    compilerBindings: RawCompilerBindings? = nil,
    diagnostics: [CompilerDiagnostic]
  ) {
    schemaVersion = Self.schemaVersion
    self.generatorVersion = generatorVersion
    self.specificationLanguageVersion = specificationLanguageVersion
    self.moduleName = moduleName
    self.sourcePath = sourcePath
    self.sourceHash = sourceHash
    self.hasPotentialDeclarationMacros = hasPotentialDeclarationMacros
    self.imports = imports
    self.declarations = declarations
    self.compilerBindings = compilerBindings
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
