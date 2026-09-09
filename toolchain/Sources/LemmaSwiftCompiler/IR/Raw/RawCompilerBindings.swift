// Compiler-produced declaration identities and reference targets for one Swift source file.
// SourceKit USRs stay at the Raw boundary; semantic resolution translates them back to the
// stable LemmaSwift symbol IDs used by proof artifacts.

public struct RawCompilerBindings: Codable, Equatable, Sendable {
  /// Every SourceKit USR owned by a Raw declaration in this module. Synthesized constructor
  /// USRs may point at their nominal declaration because no Raw initializer exists for them.
  public let targetSymbolIDsByUSR: [String: String]
  public let references: [RawCompilerReference]
  /// Types produced by SourceKit after Swift has type-checked each source expression and
  /// variable declaration. These are compiler facts, not types inferred by LemmaSwift.
  public let types: [RawCompilerType]

  public init(
    targetSymbolIDsByUSR: [String: String],
    references: [RawCompilerReference],
    types: [RawCompilerType] = []
  ) {
    self.targetSymbolIDsByUSR = targetSymbolIDsByUSR
    self.references = references
    self.types = types
  }
}

/// One type-checker result, located by the same zero-based UTF-8 offsets SwiftSyntax records.
/// `spelling` is SourceKit's fully-qualified printed type; LemmaSwift may map it into its
/// verification subset, but must not reinterpret it as a different Swift type.
public struct RawCompilerType: Codable, Equatable, Sendable {
  public enum Role: String, Codable, Equatable, Sendable {
    case expression
    case variable
  }

  public let role: Role
  public let spelling: String
  public let utf8Offset: Int
  public let utf8Length: Int
  public let isExplicit: Bool?

  public init(
    role: Role,
    spelling: String,
    utf8Offset: Int,
    utf8Length: Int,
    isExplicit: Bool? = nil
  ) {
    self.role = role
    self.spelling = spelling
    self.utf8Offset = utf8Offset
    self.utf8Length = utf8Length
    self.isExplicit = isExplicit
  }
}

/// One SourceKit reference occurrence. Line and column are one-based UTF-8 positions, matching
/// SwiftSyntax's source-location convention. `kind` is preserved for selecting call versus type
/// evidence when SourceKit reports more than one entity at the same token.
public struct RawCompilerReference: Codable, Equatable, Sendable {
  public let usr: String
  public let name: String
  public let kind: String
  public let line: Int
  public let column: Int

  public init(usr: String, name: String, kind: String, line: Int, column: Int) {
    self.usr = usr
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
