// The trailing forms that attach to an operand already parsed by SpecificationPrefixForms:
// `.member`, `(arguments)`, and `[subscript]`. A call to `forall`/`exists` with a binder
// is folded into a quantifier node here, which is why the resolver never sees them as calls.
// Called by the precedence-climbing loop in SpecificationParser.swift.

extension SpecificationExpressionParser {
  mutating func parsePostfix(_ initial: SpecificationExpression) throws
    -> SpecificationExpression
  {
    var expression = initial

    while true {
      switch current.kind {
      case .symbol("."):
        expression = try parseMemberAccess(of: expression)
      case .symbol("("):
        expression = try parseCall(of: expression)
      case .symbol("["):
        expression = try parseSubscript(of: expression)
      default:
        return expression
      }
    }
  }

  /// Each of these three runs with the cursor still on its opening symbol, and spans the
  /// result from the start of the operand it attaches to through its own closing token.
  private mutating func parseMemberAccess(of expression: SpecificationExpression) throws
    -> SpecificationExpression
  {
    advance()
    let nameToken = current
    guard case .identifier(let name) = nameToken.kind else {
      throw error("Expected member name after '.'", at: nameToken.start)
    }
    advance()

    return SpecificationExpression(
      kind: .memberAccess,
      value: name,
      children: [expression],
      span: RelativeSourceSpan(
        startUTF8Offset: expression.span.startUTF8Offset,
        endUTF8Offset: nameToken.end
      )
    )
  }

  private mutating func parseCall(of callee: SpecificationExpression) throws
    -> SpecificationExpression
  {
    let start = callee.span.startUTF8Offset
    advance()
    let arguments = try parseCallArguments()
    let close = try consume(symbol: ")")

    return makeCall(
      callee: callee,
      arguments: arguments,
      span: RelativeSourceSpan(startUTF8Offset: start, endUTF8Offset: close.end)
    )
  }

  /// Stops at the closing `)` without consuming it, so the caller owns that token's span.
  private mutating func parseCallArguments() throws -> [SpecificationExpression] {
    guard !isCurrent(symbol: ")") else { return [] }

    var arguments: [SpecificationExpression] = []
    repeat {
      arguments.append(try parseExpression(minimumPrecedence: 0))
    } while consumeIf(symbol: ",") != nil
    return arguments
  }

  private mutating func parseSubscript(of expression: SpecificationExpression) throws
    -> SpecificationExpression
  {
    let start = expression.span.startUTF8Offset
    advance()
    let subscriptExpression = try parseExpression(minimumPrecedence: 0)
    let close = try consume(symbol: "]")

    return SpecificationExpression(
      kind: .subscriptAccess,
      children: [expression, subscriptExpression],
      span: RelativeSourceSpan(startUTF8Offset: start, endUTF8Offset: close.end)
    )
  }

  /// Recognises `forall(binder, body)` / `exists(binder, body)` and builds a quantifier;
  /// anything else stays an ordinary call node.
  private func makeCall(
    callee: SpecificationExpression,
    arguments: [SpecificationExpression],
    span: RelativeSourceSpan
  ) -> SpecificationExpression {
    if let quantifier = quantifierForm(callee: callee, arguments: arguments) {
      return SpecificationExpression(
        kind: .quantifier,
        value: quantifier.name,
        names: [quantifier.binder],
        children: [quantifier.body],
        span: span
      )
    }

    return SpecificationExpression(
      kind: .call,
      children: [callee] + arguments,
      span: span
    )
  }

  /// Nil for every call that is not a quantifier. A quantifier is spelled as a call whose
  /// callee is the bare name `forall` or `exists` and whose first argument is the single
  /// bound identifier — a shadowed local of that name would still parse as a quantifier.
  private func quantifierForm(
    callee: SpecificationExpression,
    arguments: [SpecificationExpression]
  ) -> QuantifierForm? {
    guard callee.kind == .identifier,
      let name = callee.value,
      Self.quantifierNames.contains(name),
      arguments.count == 2,
      arguments[0].kind == .identifier,
      let binder = arguments[0].value
    else { return nil }

    return QuantifierForm(name: name, binder: binder, body: arguments[1])
  }

  private static let quantifierNames: Set<String> = ["forall", "exists"]
}

/// A call that turned out to be a quantifier, decomposed into the parts the node needs.
private struct QuantifierForm {
  let name: String
  let binder: String
  let body: SpecificationExpression
}
