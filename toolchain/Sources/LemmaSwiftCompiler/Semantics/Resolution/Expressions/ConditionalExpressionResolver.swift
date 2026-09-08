// Resolves `condition ? thenValue : elseValue` while flowing one expected type through both arms.

extension ExpressionResolver {
  func resolveConditional(
    condition: ParsedExpression,
    thenValue: ParsedExpression,
    elseValue: ParsedExpression,
    span: SourceSpan,
    expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TypedExpression? {
    guard let typedCondition = resolveExpression(condition, expected: .boolean, context: &context)
    else { return nil }
    guard let typedThen = resolveExpression(thenValue, expected: expected, context: &context)
    else { return nil }
    guard
      let typedElse = resolveExpression(
        elseValue, expected: expected ?? typedThen.type, context: &context),
      types.requireType(typedElse.type, equals: typedThen.type, span: typedElse.span)
    else { return nil }
    return TypedExpression(
      kind: .conditional(
        condition: typedCondition, thenValue: typedThen, elseValue: typedElse),
      type: typedThen.type,
      span: span
    )
  }
}
