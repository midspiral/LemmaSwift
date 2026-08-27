// The unary half of expression resolution: the verification subset accepts exactly two prefix
// operators, logical `!` and arithmetic `-`, and rejects everything else by name. Sits alongside
// BinaryOperatorResolver.swift, which does the same job for the infix operators.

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
      sink.diagnostic(
        code: "semantic.unary.unsupported",
        message: "Unary operator '\(operation)' is unsupported.",
        span: span
      )
      return nil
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

  /// Negation needs a signed bounded integer: unsigned widths have no negative values, and the
  /// unbounded tower has no overflow story the backend can discharge.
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
      // Reported in addition to anything the operand already reported, so the reason the
      // operator itself is rejected is always stated.
      sink.diagnostic(
        code: "semantic.unary.unsupported",
        message: "Unary '-' requires a signed bounded integer.",
        span: span
      )
      return nil
    }
    return TypedExpression(
      kind: .unary(operator: .negate, operand: typedOperand),
      type: typedOperand.type,
      span: span
    )
  }
}
