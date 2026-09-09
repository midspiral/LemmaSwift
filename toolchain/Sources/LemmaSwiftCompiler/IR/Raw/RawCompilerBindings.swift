// Compiler-produced declaration identities and reference targets for one Swift source file.
// SourceKit USRs stay at the Raw boundary; semantic resolution translates them back to the
// stable LemmaSwift symbol IDs used by proof artifacts.

public struct RawCompilerBindings: Codable, Equatable, Sendable {
  /// Every SourceKit USR owned by a Raw declaration in this module. Synthesized constructor
  /// USRs may point at their nominal declaration because no Raw initializer exists for them.
  public let targetSymbolIDsByUSR: [String: String]
  public let references: [RawCompilerReference]

  public init(
    targetSymbolIDsByUSR: [String: String],
    references: [RawCompilerReference]
  ) {
    self.targetSymbolIDsByUSR = targetSymbolIDsByUSR
    self.references = references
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
