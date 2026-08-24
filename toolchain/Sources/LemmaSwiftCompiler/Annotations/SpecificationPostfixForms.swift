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
        if isQuantifierName(expression) {
          expression = try parseQuantifier(of: expression)
        } else {
          expression = try parseCall(of: expression)
        }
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

    return SpecificationExpression(
      kind: .call,
      children: [callee] + arguments,
      span: RelativeSourceSpan(startUTF8Offset: start, endUTF8Offset: close.end)
    )
  }

  /// Parses the shared `forall(name (: type)?, body)` and `exists(...)` grammar directly. A
  /// typed binder is not an expression, so trying to route it through ordinary call arguments
  /// would either discard the type or make `:` look like a binary operator.
  private mutating func parseQuantifier(of callee: SpecificationExpression) throws
    -> SpecificationExpression
  {
    let start = callee.span.startUTF8Offset
    let name = callee.value ?? "<missing>"
    advance()
    let binderToken = current
    guard case .identifier(let binder) = binderToken.kind else {
      throw error("Expected quantifier binder", at: binderToken.start)
    }
    advance()

    var binderType: String?
    if consumeIf(symbol: ":") != nil {
      let typeToken = current
      guard case .identifier(let spelling) = typeToken.kind else {
        throw error("Expected quantifier binder type after ':'", at: typeToken.start)
      }
      binderType = spelling
      advance()
    }

    _ = try consume(symbol: ",")
    let body = try parseExpression(minimumPrecedence: 0)
    let close = try consume(symbol: ")")
    return SpecificationExpression(
      kind: .quantifier,
      value: name,
      names: [binder],
      binderType: binderType,
      children: [body],
      span: RelativeSourceSpan(startUTF8Offset: start, endUTF8Offset: close.end)
    )
  }

  /// Stops at the closing `)` without consuming it, so the caller owns that token's span.
  private mutating func parseCallArguments() throws -> [SpecificationExpression] {
    guard !isCurrent(symbol: ")") else { return [] }

    var arguments: [SpecificationExpression] = []
    repeat {
      try rejectArgumentLabel()
      arguments.append(try parseExpression(minimumPrecedence: 0))
    } while consumeIf(symbol: ",") != nil
    return arguments
  }

  /// `label: value` is Swift's call syntax, not the specification dialect's. The dialect is
  /// positional — shared with LemmaScript, which has no argument labels — and each argument's
  /// label is read from the Swift declaration instead. Without this check a written label dies
  /// as `Expected ')'`, a dead end that reads like a parser defect rather than a rule.
  private mutating func rejectArgumentLabel() throws {
    if case .identifier = current.kind, peek.kind == .symbol(":") {
      throw error(
        "Specification calls are positional; omit the argument label — it is read from the Swift declaration",
        at: current.start
      )
    }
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

  private func isQuantifierName(_ expression: SpecificationExpression) -> Bool {
    expression.kind == .identifier
      && Self.quantifierNames.contains(expression.value ?? "")
  }

  private static let quantifierNames: Set<String> = ["forall", "exists"]
}
