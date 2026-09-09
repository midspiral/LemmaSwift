// Compiler-produced reference targets and inferred types for one Swift source file.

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

/// A compiler-inferred type attached to an exact UTF-8 source range. Expression facts cover
/// values and calls; variable facts cover binding identifiers whose type was inferred by Swift.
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

/// One SourceKit reference occurrence. Line and column are one-based UTF-8 positions, matching
/// SwiftSyntax's source-location convention. `kind` is preserved for selecting call versus type
/// evidence when SourceKit reports more than one entity at the same token.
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

/// The source files a compiler binding provider receives after syntax extraction. Keeping both
/// paths lets Workspace retain reproducible logical paths while SourceKit reads absolute files.
public struct CompilerBindingSource: Equatable, Sendable {
  public let absolutePath: String
  public let logicalPath: String
  public let moduleName: String?

  public init(absolutePath: String, logicalPath: String, moduleName: String?) {
    self.absolutePath = absolutePath
    self.logicalPath = logicalPath
    self.moduleName = moduleName
  }
}

public protocol CompilerBindingProvider: Sendable {
  func bind(
    _ bundle: RawExtractionBundle,
    sources: [CompilerBindingSource]
  ) throws -> RawExtractionBundle
}
