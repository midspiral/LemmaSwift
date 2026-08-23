// The leading form of a specification operand: a literal, an identifier, `\result`,
// a prefix `!`/`-`, a parenthesised expression, or a lambda — the last two share the same
// `(` opener, so this file also owns the backtracking that tells them apart.
// Called by the precedence-climbing loop in SpecificationParser.swift.

extension SpecificationExpressionParser {
  mutating func parsePrefix() throws -> SpecificationExpression {
    let token = current

    if let leaf = parseLeaf(token) { return leaf }

    switch token.kind {
    case .symbol("!"), .symbol("-"):
      lastOperandWasParenthesised = false
      return try parseUnary(token)
    case .symbol("("):
      // Recorded because the tree cannot show it: `a == (b < c)` and `a == b < c` build the same
      // node, and only the first is something the author actually said.
      let grouped = try parseParenthesised()
      lastOperandWasParenthesised = true
      return grouped
    default:
      throw error("Expected a specification expression", at: token.start)
    }
  }

  /// The operand forms that are exactly one token. Returns nil — leaving the cursor
  /// where it was — for a token that opens a larger form, so `parsePrefix` can go on.
  ///
  /// Kept whole despite its length: every arm is a single expression, so this is a
  /// token-kind-to-node-kind table that happens to be spelled as a switch. Splitting it
  /// would hide the one thing worth seeing here, which is that the table is exhaustive.
  private mutating func parseLeaf(_ token: SpecificationToken) -> SpecificationExpression? {
    let leaf: SpecificationExpression
    switch token.kind {
    case .identifier(let name):
      leaf = SpecificationExpression(kind: .identifier, value: name, span: span(of: token))
    case .integer(let value):
      leaf = SpecificationExpression(kind: .integerLiteral, value: value, span: span(of: token))
    case .string(let value):
      leaf = SpecificationExpression(kind: .stringLiteral, value: value, span: span(of: token))
    case .boolean(let value):
      leaf = SpecificationExpression(kind: .booleanLiteral, value: value, span: span(of: token))
    case .undefined:
      leaf = SpecificationExpression(kind: .undefinedLiteral, span: span(of: token))
    case .result:
      leaf = SpecificationExpression(kind: .result, span: span(of: token))
    case .symbol, .end:
      return nil
    }
    advance()
    return leaf
  }

  /// `!` and `-` bind tighter than every binary operator, which is what precedence 9
  /// buys: it sits one above the highest entry in the binary precedence table.
  private mutating func parseUnary(_ token: SpecificationToken) throws -> SpecificationExpression {
    guard case .symbol(let operation) = token.kind else { preconditionFailure() }
    advance()
    // Match Swift's special literal rule before the positive 2^63 magnitude reaches the Int64
    // IR carrier. Parenthesising the magnitude does not enter this path, just as it does not make
    // that otherwise overflowing positive literal valid Swift.
    if operation == "-", case .integer(let magnitude) = current.kind,
      ASCII.isInt64MinimumMagnitude(magnitude)
    {
      let end = current.end
      advance()
      return SpecificationExpression(
        kind: .integerLiteral,
        value: String(Int64.min),
        span: RelativeSourceSpan(startUTF8Offset: token.start, endUTF8Offset: end)
      )
    }
    let operand = try parseExpression(minimumPrecedence: 9)
    return SpecificationExpression(
      kind: .unary,
      value: operation,
      children: [operand],
      span: RelativeSourceSpan(
        startUTF8Offset: token.start, endUTF8Offset: operand.span.endUTF8Offset)
    )
  }

  /// A grouping keeps the span of the expression inside it, not of the brackets, so
  /// `(x) + 1` reports the same caret for `x` as `x + 1` does.
  private mutating func parseParenthesised() throws -> SpecificationExpression {
    if let lambda = try parseLambdaIfPresent() {
      return lambda
    }
    advance()
    let expression = try parseExpression(minimumPrecedence: 0)
    _ = try consume(symbol: ")")
    return expression
  }

  /// Returns nil, and rewinds the cursor, when the `(` opens a plain parenthesised
  /// expression instead of a lambda parameter list. Attempted before `(` is consumed.
  private mutating func parseLambdaIfPresent() throws -> SpecificationExpression? {
    let savedIndex = index
    let open = current
    advance()

    guard let names = parseLambdaParameterNames(),
      consumeIf(symbol: ")") != nil,
      consumeIf(symbol: "=>") != nil
    else {
      index = savedIndex
      return nil
    }

    let body = try parseExpression(minimumPrecedence: 0)
    return SpecificationExpression(
      kind: .lambda,
      names: names,
      children: [body],
      span: RelativeSourceSpan(startUTF8Offset: open.start, endUTF8Offset: body.span.endUTF8Offset)
    )
  }

  /// The comma-separated identifiers after `(`, or nil if what follows is not a
  /// parameter list at all. The cursor may be left mid-list on nil; the caller rewinds.
  private mutating func parseLambdaParameterNames() -> [String]? {
    guard !isCurrent(symbol: ")") else { return [] }

    var names: [String] = []
    while true {
      guard case .identifier(let name) = current.kind else { return nil }
      names.append(name)
      advance()
      if consumeIf(symbol: ",") == nil { return names }
    }
  }
}
