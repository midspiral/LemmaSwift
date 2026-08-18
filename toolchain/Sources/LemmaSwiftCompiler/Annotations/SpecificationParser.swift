// Parses specification text (the argument of `//@ requires`, `//@ ensures`, …) into a
// SpecificationExpression tree — the second half of the parse stage for annotations.
// This file holds the public entry point, the precedence-climbing loop that folds binary
// operators, and the token cursor. The operand grammar lives in SpecificationPrefixForms
// and SpecificationPostfixForms.

/// The parse-stage entry point for annotation specifications.
public struct SpecificationParser: Sendable {
  public init() {}

  /// Parses one complete specification and rejects anything left over after it, so a
  /// typo such as `x > 0 y` fails here rather than silently dropping the tail.
  public func parse(_ source: String) throws -> SpecificationExpression {
    var parser = try SpecificationExpressionParser(source: source)
    return try parser.parse()
  }
}

/// Recursive-descent parser with precedence climbing over the lexer's token array.
struct SpecificationExpressionParser {
  private let tokens: [SpecificationToken]

  // Internal, not private, because `parseLambdaIfPresent` in SpecificationPrefixForms.swift
  // rewinds it to back out of a `(` that turned out to open a plain parenthesised
  // expression rather than a lambda parameter list.
  var index = 0

  init(source: String) throws {
    var lexer = SpecificationLexer(source: source)
    tokens = try lexer.lex()
  }

  mutating func parse() throws -> SpecificationExpression {
    let expression = try parseExpression(minimumPrecedence: 0)
    guard case .end = current.kind else {
      throw error("Unexpected token after specification expression", at: current.start)
    }
    return expression
  }

  /// Folds binary operators of at least `minimumPrecedence` around operands supplied by
  /// `parsePrefix`/`parsePostfix`.
  mutating func parseExpression(minimumPrecedence: Int) throws -> SpecificationExpression {
    var left = try parsePrefix()
    left = try parsePostfix(left)

    while case .symbol(let operation) = current.kind,
      let precedence = Self.precedence[operation],
      precedence >= minimumPrecedence
    {
      advance()
      let right = try parseRightOperand(of: operation, at: precedence)
      left = makeBinary(operation: operation, left: left, right: right)
    }

    return left
  }

  /// The operand to the right of `operation`. A right-associative operator re-enters at
  /// its own precedence rather than one above it, which is what makes `a ==> b ==> c`
  /// fold as `a ==> (b ==> c)`.
  private mutating func parseRightOperand(of operation: String, at precedence: Int) throws
    -> SpecificationExpression
  {
    let nextMinimum = Self.rightAssociative.contains(operation) ? precedence : precedence + 1
    let right = try parseExpression(minimumPrecedence: nextMinimum)
    return try parsePostfix(right)
  }

  /// The binary node spans from the start of its left operand to the end of its right,
  /// so the operator token itself never widens or narrows the reported range.
  private func makeBinary(
    operation: String,
    left: SpecificationExpression,
    right: SpecificationExpression
  ) -> SpecificationExpression {
    SpecificationExpression(
      kind: .binary,
      value: operation,
      children: [left, right],
      span: RelativeSourceSpan(
        startUTF8Offset: left.span.startUTF8Offset,
        endUTF8Offset: right.span.endUTF8Offset
      )
    )
  }

  // MARK: - Token cursor

  @discardableResult
  mutating func consume(symbol: String) throws -> SpecificationToken {
    guard case .symbol(let actual) = current.kind, actual == symbol else {
      throw error("Expected '\(symbol)'", at: current.start)
    }
    let token = current
    advance()
    return token
  }

  mutating func consumeIf(symbol: String) -> SpecificationToken? {
    guard case .symbol(let actual) = current.kind, actual == symbol else { return nil }
    let token = current
    advance()
    return token
  }

  func isCurrent(symbol: String) -> Bool {
    current.kind == .symbol(symbol)
  }

  var current: SpecificationToken {
    tokens[index]
  }

  /// Stops on the trailing `.end` token, so an over-advance is harmless rather than fatal.
  mutating func advance() {
    if index < tokens.count - 1 { index += 1 }
  }

  func span(of token: SpecificationToken) -> RelativeSourceSpan {
    RelativeSourceSpan(startUTF8Offset: token.start, endUTF8Offset: token.end)
  }

  func error(_ message: String, at offset: Int) -> SpecificationParseError {
    SpecificationParseError(message: message, utf8Offset: offset)
  }

  // MARK: - Operator table

  // The Swift-body grammar (Semantics/BodyParsing/RawBodyParser+Expressions.swift) keeps its
  // own copy of these precedences, assigning every operator the same level as this table
  // does today. The two tables are deliberately not shared: they are free to diverge, and
  // they already do on associativity.
  private static let precedence: [String: Int] = [
    "<==>": 1,
    "==>": 2,
    "||": 3,
    "&&": 4,
    "===": 5,
    "!==": 5,
    "==": 5,
    "!=": 5,
    "<": 6,
    "<=": 6,
    ">": 6,
    ">=": 6,
    "+": 7,
    "-": 7,
    "*": 8,
    "/": 8,
    "%": 8,
  ]

  // Must stay private to this parser. The body grammar folds every operator to the left;
  // if it ever picked up this set, `a ==> b ==> c` would silently re-associate from
  // a ==> (b ==> c) to (a ==> b) ==> c — a different truth function in a verifier.
  private static let rightAssociative: Set<String> = ["==>"]
}
