import Foundation

public struct BindingReport: Codable, Equatable, Sendable {
  public let source: String
  public let module: String
  public let declarations: [CompilerDeclaration]
  public let references: [CompilerReference]
  public let types: [CompilerTypeFact]

  public init(
    source: String,
    module: String,
    declarations: [CompilerDeclaration],
    references: [CompilerReference],
    types: [CompilerTypeFact]
  ) {
    self.source = source
    self.module = module
    self.declarations = declarations
    self.references = references
    self.types = types
  }
}

public struct CompilerDeclaration: Codable, Equatable, Hashable, Sendable {
  public let usr: String
  public let name: String
  public let kind: String
  public let line: Int
  public let column: Int
}

public struct CompilerReference: Codable, Equatable, Hashable, Sendable {
  public let targetUSR: String
  public let name: String
  public let kind: String
  public let line: Int
  public let column: Int
}

public struct CompilerTypeFact: Codable, Equatable, Hashable, Sendable {
  public let kind: CompilerTypeFactKind
  public let offset: Int
  public let length: Int
  public let type: String
}

public enum CompilerTypeFactKind: String, Codable, Sendable {
  case expression
  case variable
}

public struct CompilerSymbol: Codable, Equatable, Sendable {
  public let usr: String
  public let name: String
  public let type: String
  public let kind: String
  public let declarationOffset: Int?
}
