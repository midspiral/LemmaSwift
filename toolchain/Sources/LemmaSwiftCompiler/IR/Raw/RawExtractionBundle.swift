// Codable output of syntax extraction and compiler binding.
public struct RawExtractionBundle: Codable, Equatable, Sendable {
  public let schemaVersion: Int
  public let files: [RawSourceFile]

  public init(files: [RawSourceFile]) {
    schemaVersion = RawSourceFile.schemaVersion
    self.files = files
  }
}

public struct RawSourceFile: Codable, Equatable, Sendable {
  /// v8-v10 add conditionals, enum raw values, macro flags, and mutable collections.
  /// v11-v12 add SourceKit identities and inferred expression/variable types.
  public static let schemaVersion = 12

  public let schemaVersion: Int
  public let generatorVersion: String
  public let specificationLanguageVersion: String
  public let moduleName: String?
  public let sourcePath: String
  public let sourceHash: String
  /// True when unexpanded syntax could generate declarations or replace a body.
  public let hasPotentialDeclarationMacros: Bool
  public let imports: [RawImport]
  public let declarations: [RawDeclaration]
  /// Nil means this file came from syntax-only extraction and cannot be semantically resolved.
  public package(set) var compilerBindings: RawCompilerBindings?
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

/// Compiler-selected identities and inferred types for one Swift file.
public struct RawCompilerBindings: Codable, Equatable, Sendable {
  public let references: [RawCompilerReference]
  public let typeFacts: [RawCompilerTypeFact]

  public init(
    references: [RawCompilerReference],
    typeFacts: [RawCompilerTypeFact] = []
  ) {
    self.references = references
    self.typeFacts = typeFacts
  }
}

public enum RawCompilerTypeFactKind: String, Codable, Equatable, Sendable {
  case expression
  case variable
}

/// A compiler-inferred type attached to an exact UTF-8 source range.
public struct RawCompilerTypeFact: Codable, Equatable, Sendable {
  public let kind: RawCompilerTypeFactKind
  public let utf8Offset: Int
  public let utf8Length: Int
  public let type: RawTypeReference

  public init(
    kind: RawCompilerTypeFactKind,
    utf8Offset: Int,
    utf8Length: Int,
    type: RawTypeReference
  ) {
    self.kind = kind
    self.utf8Offset = utf8Offset
    self.utf8Length = utf8Length
    self.type = type
  }
}

/// One SourceKit reference occurrence at a one-based UTF-8 source position.
public struct RawCompilerReference: Codable, Equatable, Sendable {
  public let usr: String
  public let targetSymbolID: String?
  public let name: String
  public let kind: String
  public let line: Int
  public let column: Int

  public init(
    usr: String,
    targetSymbolID: String? = nil,
    name: String,
    kind: String,
    line: Int,
    column: Int
  ) {
    self.usr = usr
    self.targetSymbolID = targetSymbolID
    self.name = name
    self.kind = kind
    self.line = line
    self.column = column
  }
}
