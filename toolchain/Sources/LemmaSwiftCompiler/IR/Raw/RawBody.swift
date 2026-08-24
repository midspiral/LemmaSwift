// The function body as the frontend extracted it. The lowered `statements` are what `resolve`
// verifies — the frontend translates swift-syntax into that tree directly, so no later stage
// re-parses Swift. The verbatim `syntax` tree is retained for extraction fidelity, and
// constructs the frontend cannot represent are recorded rather than dropped, so the resolver
// can say what it refused and where.

/// A declaration's body as preserved for resolution.
public struct RawBody: Codable, Equatable, Sendable {
  public let status: RawBodyStatus
  public let syntax: RawSyntaxNode?
  public let unsupportedSyntax: [RawUnsupportedSyntax]
  /// The body lowered to the verification subset's statement tree, when lowering succeeded.
  public let statements: [ParsedStatement]?
  /// Why lowering failed. Recorded for every preserved body but surfaced only when the
  /// declaration is selected, so unverified code may contain what the subset cannot express.
  public let loweringFailure: CompilerDiagnostic?

  public init(
    status: RawBodyStatus,
    syntax: RawSyntaxNode?,
    unsupportedSyntax: [RawUnsupportedSyntax] = [],
    statements: [ParsedStatement]? = nil,
    loweringFailure: CompilerDiagnostic? = nil
  ) {
    self.status = status
    self.syntax = syntax
    self.unsupportedSyntax = unsupportedSyntax
    self.statements = statements
    self.loweringFailure = loweringFailure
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
