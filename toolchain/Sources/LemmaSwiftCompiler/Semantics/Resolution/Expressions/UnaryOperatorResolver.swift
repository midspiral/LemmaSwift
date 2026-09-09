extension ExpressionResolver {
  func resolveUnary(
    _ operation: String,
    operand: ParsedExpression,
    span: SourceSpan,
    expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TypedExpression? {
    switch operation {
    case "!":
      return resolveLogicalNot(operand, span: span, expected: expected, context: &context)
    case "-":
      return resolveNegation(operand, span: span, expected: expected, context: &context)
    default:
      return sink.reject(
        "semantic.unary.unsupported", "Unary operator '\(operation)' is unsupported.", at: span)
    }
  }

  private func resolveLogicalNot(
    _ operand: ParsedExpression,
    span: SourceSpan,
    expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TypedExpression? {
    guard
      let typedOperand = resolveExpression(
        operand,
        expected: .boolean,
        context: &context
      ), types.requireExpected(.boolean, expected: expected, span: span),
      types.requireType(typedOperand.type, equals: .boolean, span: typedOperand.span)
    else { return nil }
    return TypedExpression(
      kind: .unary(operator: .logicalNot, operand: typedOperand),
      type: .boolean,
      span: span
    )
  }

  private func resolveNegation(
    _ operand: ParsedExpression,
    span: SourceSpan,
    expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TypedExpression? {
    let contextualType = types.optionalInjectionSourceType(for: expected)
    let expectedInteger = contextualType?.isInteger == true ? contextualType : nil
    guard
      let typedOperand = resolveExpression(
        operand,
        expected: expectedInteger,
        context: &context
      ), typedOperand.type.isInteger,
      types.isSignedInteger(typedOperand.type),
      types.requireExpected(typedOperand.type, expected: expected, span: span)
    else {
      return sink.reject(
        "semantic.unary.unsupported", "Unary '-' requires a signed bounded integer.", at: span)
    }
    return TypedExpression(
      kind: .unary(operator: .negate, operand: typedOperand),
      type: typedOperand.type,
      span: span
    )
  }
}
