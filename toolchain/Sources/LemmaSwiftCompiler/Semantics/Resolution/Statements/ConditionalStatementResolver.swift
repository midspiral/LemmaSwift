// Resolves conditional branches with isolated lexical scopes.

extension StatementResolver {
  func resolveIfElse(
    condition: ParsedExpression,
    thenBody: [ParsedStatement],
    elseBody: [ParsedStatement],
    span: SourceSpan,
    context: inout ExpressionContext
  ) -> TypedStatement? {
    guard
      let typedCondition = expressions.resolveExpression(
        condition,
        expected: .boolean,
        context: &context
      ),
      types.requireType(typedCondition.type, equals: .boolean, span: typedCondition.span)
    else { return nil }
    // A binding declared in one branch cannot leak into the other, or past the `if`.
    var thenContext = context
    var elseContext = context
    let typedThen = resolveStatements(thenBody, context: &thenContext)
    let typedElse = resolveStatements(elseBody, context: &elseContext)
    return .ifElse(
      condition: typedCondition,
      thenBody: typedThen,
      elseBody: typedElse,
      span: span
    )
  }
}
