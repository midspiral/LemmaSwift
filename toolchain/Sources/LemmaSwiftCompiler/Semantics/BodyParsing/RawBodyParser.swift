// Parses the preserved Swift body syntax of a selected declaration into the
// Parsed tree that semantic resolution consumes.
// This file owns the token storage and every primitive that walks it; the
// statement, expression and type grammars live in sibling files.

struct RawBodyParser {
  private var tokens: [ParsedToken]
  private var index = 0

  init(body: RawBody) throws {
    guard let syntax = body.syntax else {
      throw RawBodyParseError(
        code: "semantic.body.missing-syntax",
        message: "The selected declaration has no preserved body syntax.",
        span: SourceSpan(
          file: "<unknown>",
          start: SourcePosition(utf8Offset: 0, line: 1, column: 1),
          end: SourcePosition(utf8Offset: 0, line: 1, column: 1)
        )
      )
    }
    tokens = Self.tokens(in: syntax)
  }

  /// The check order here is load-bearing: an empty body is legal, recovery
  /// tokens are rejected before the grammar ever sees them, and trailing syntax
  /// is only reported once the block has closed.
  mutating func parse() throws -> [ParsedStatement] {
    guard !tokens.isEmpty else { return [] }
    try requireNoRecoveryTokens()
    try requireBlockStart()
    let statements = try parseBlockContents()
    try requireNothingTrailing()
    return statements
  }

  private func requireNoRecoveryTokens() throws {
    guard !tokens.contains(where: \.isMissing) else {
      throw error(
        code: "semantic.body.missing-token",
        message: "The selected declaration contains parser-recovery tokens."
      )
    }
  }

  private mutating func requireBlockStart() throws {
    guard consumeIf("{") else {
      throw error(
        code: "semantic.body.expected-block",
        message: "A selected declaration body must be a Swift code block."
      )
    }
  }

  private func requireNothingTrailing() throws {
    guard isAtEnd else {
      throw error(
        code: "semantic.body.trailing-syntax",
        message: "Unsupported syntax follows the selected declaration body."
      )
    }
  }

  // MARK: - Token cursor

  var current: ParsedToken? {
    guard index < tokens.count else { return nil }
    return tokens[index]
  }

  var currentText: String? { current?.text }

  var peekText: String? {
    guard index + 1 < tokens.count else { return nil }
    return tokens[index + 1].text
  }

  var previousSpan: SourceSpan? {
    guard index > 0, index - 1 < tokens.count else { return nil }
    return tokens[index - 1].span
  }

  var isAtEnd: Bool { index >= tokens.count }

  mutating func advance() {
    if !isAtEnd { index += 1 }
  }

  /// Removes and returns loop clauses attached to the first statement inside a loop body. Other
  /// annotations stay on that statement: an `assert` at loop entry is still a proof step there,
  /// while `invariant` and `decreases` describe the enclosing loop in LemmaScript placement.
  ///
  /// This rule also resolves the otherwise ambiguous nested-loop boundary. When the first body
  /// statement is itself a loop, its leading loop clauses belong to the enclosing loop. Clauses
  /// for the nested loop can be written as the nested body's prefix. This is LemmaScript's
  /// attachment rule and lets its nested-loop annotations paste without edits.
  mutating func takeLoopBodyPrefixDirectives() -> [RawAnnotation] {
    guard index < tokens.count else { return [] }
    let loopDirectives = tokens[index].annotations.filter(\.kind.isLoopClause)
    guard !loopDirectives.isEmpty else { return [] }
    tokens[index].annotations.removeAll { $0.kind.isLoopClause }
    return loopDirectives
  }

  @discardableResult
  mutating func consumeIf(_ text: String) -> Bool {
    guard currentText == text else { return false }
    advance()
    return true
  }

  mutating func consumeIdentifier(_ message: String) throws -> ParsedToken {
    guard let token = current, ASCII.isIdentifier(token.text) else {
      throw error(code: "semantic.syntax.expected-identifier", message: message)
    }
    advance()
    return token
  }

  // MARK: - Errors and spans

  /// The fallback chain decides the span of every body diagnostic: the token in
  /// hand, else the last token seen, else a placeholder for an empty body.
  func error(code: String, message: String) -> RawBodyParseError {
    RawBodyParseError(code: code, message: message, span: current?.span ?? tokens.last?.span ?? emptySpan)
  }

  private var emptySpan: SourceSpan {
    SourceSpan(
      file: "<unknown>",
      start: SourcePosition(utf8Offset: 0, line: 1, column: 1),
      end: SourcePosition(utf8Offset: 0, line: 1, column: 1)
    )
  }

  /// A span running from the start of `start` to the end of `end`, keeping the
  /// file of `start`.
  func joined(_ start: SourceSpan, _ end: SourceSpan) -> SourceSpan {
    SourceSpan(file: start.file, start: start.start, end: end.end)
  }

  // MARK: - Token flattening

  private static func tokens(in node: RawSyntaxNode) -> [ParsedToken] {
    let own = node.token.map {
      [ParsedToken(text: $0.text, span: node.span, isMissing: $0.isMissing)]
    } ?? []
    var flattened = own + node.children.flatMap(tokens)
    // A statement's annotations sit on the node, but the parser reads tokens — so they move to
    // the first token of the statement they govern, which is where the parser looks for them.
    if !node.annotations.isEmpty, !flattened.isEmpty {
      flattened[0].annotations = node.annotations + flattened[0].annotations
    }
    return flattened
  }
}

struct RawBodyParseError: Error, Sendable {
  let code: String
  let message: String
  let span: SourceSpan
}

/// One flattened token of a preserved body, carrying the span of the syntax node
/// it came from so diagnostics can point back at the original source.
struct ParsedToken: Sendable {
  let text: String
  let span: SourceSpan
  let isMissing: Bool
  /// The `//@` directives written above the statement this token begins. Carried on the token
  /// because the parser reads a flat token stream, and this is where a statement starts.
  var annotations: [RawAnnotation] = []
}

private extension AnnotationKind {
  var isLoopClause: Bool { self == .invariant || self == .decreases }
}
