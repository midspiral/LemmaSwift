// The function body the extractor preserves verbatim as a syntax tree, so `resolve` can
// re-parse it without depending on SwiftSyntax. Constructs the extractor cannot represent
// are recorded rather than dropped, so the resolver can say what it refused and where.

/// A declaration's body as preserved for later re-parsing.
public struct RawBody: Codable, Equatable, Sendable {
  public let status: RawBodyStatus
  public let syntax: RawSyntaxNode?
  public let unsupportedSyntax: [RawUnsupportedSyntax]

  public init(
    status: RawBodyStatus,
    syntax: RawSyntaxNode?,
    unsupportedSyntax: [RawUnsupportedSyntax] = []
  ) {
    self.status = status
    self.syntax = syntax
    self.unsupportedSyntax = unsupportedSyntax
  }
}

/// `absent` covers both a body-less declaration and one the extractor chose not to
/// preserve; either way `resolve` has nothing to verify.
public enum RawBodyStatus: String, Codable, Equatable, Sendable {
  case absent
  case syntaxPreserved
}

/// A node of the preserved body tree. Leaf nodes carry `token`; interior nodes carry
/// `children`.
public struct RawSyntaxNode: Codable, Equatable, Sendable {
  public let kind: String
  public let token: RawSyntaxToken?
  public let children: [RawSyntaxNode]
  public let span: SourceSpan
  /// The `//@` directives written directly above this node. Loop invariants live in comments
  /// inside a body, and swift-syntax carries comments as trivia, so preserving the tree alone
  /// would drop them — they are recorded here instead, on the statement they govern.
  public let annotations: [RawAnnotation]

  public init(
    kind: String,
    token: RawSyntaxToken?,
    children: [RawSyntaxNode],
    span: SourceSpan,
    annotations: [RawAnnotation] = []
  ) {
    self.kind = kind
    self.token = token
    self.children = children
    self.span = span
    self.annotations = annotations
  }
}

/// A leaf token. `isMissing` marks a token the parser synthesised while recovering from
/// a syntax error; `resolve` refuses any body that contains one rather than guessing.
public struct RawSyntaxToken: Codable, Equatable, Sendable {
  public let kind: String
  public let text: String
  public let isMissing: Bool

  public init(kind: String, text: String, isMissing: Bool) {
    self.kind = kind
    self.text = text
    self.isMissing = isMissing
  }
}

/// A construct inside a preserved body that the extractor could not represent.
public struct RawUnsupportedSyntax: Codable, Equatable, Sendable {
  public let kind: String
  public let reason: String
  public let span: SourceSpan

  public init(kind: String, reason: String, span: SourceSpan) {
    self.kind = kind
    self.reason = reason
    self.span = span
  }
}
