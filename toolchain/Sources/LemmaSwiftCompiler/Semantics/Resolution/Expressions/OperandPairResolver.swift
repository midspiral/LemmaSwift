extension ExpressionResolver {
  func resolveBooleanPair(
    _ node: ParsedBinaryExpression, expected: SemanticType?, context: inout ExpressionContext
  ) -> TypedOperandPair? {
    guard types.requireExpected(.boolean, expected: expected, span: node.span) else { return nil }
    return resolvePair(node.left, node.right, matching: .boolean, context: &context)
  }

  func resolveComparablePair(
    _ left: ParsedExpression, _ right: ParsedExpression, context: inout ExpressionContext
  ) -> TypedOperandPair? {
    if left.needsExpectedType, !right.needsExpectedType {
      return resolvePairTypedBySecond(left, right, context: &context)
    }
    return resolvePairTypedByFirst(left, right, context: &context)
  }

  func resolveIntegerPair(
    _ left: ParsedExpression, _ right: ParsedExpression, expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TypedOperandPair? {
    let pair: TypedOperandPair?
    if let expected {
      pair = expected.isInteger
        ? resolvePair(left, right, matching: expected, context: &context) : nil
    } else if left.isIntegerLiteral, !right.isIntegerLiteral {
      pair = resolvePairTypedBySecond(left, right, context: &context)
    } else {
      pair = resolvePairTypedByFirst(left, right, context: &context)
    }
    guard let pair, pair.left.type.isInteger else {
      sink.diagnostic(
        code: "semantic.integer.required",
        message: "Arithmetic and ordered comparison require matching bounded integer operands.",
        span: left.span)
      return nil
    }
    return pair
  }

  private func resolvePair(
    _ left: ParsedExpression, _ right: ParsedExpression, matching type: SemanticType,
    context: inout ExpressionContext
  ) -> TypedOperandPair? {
    guard let left = resolveExpression(left, expected: type, context: &context),
      let right = resolveExpression(right, expected: type, context: &context),
      types.requireType(left.type, equals: type, span: left.span),
      types.requireType(right.type, equals: type, span: right.span)
    else { return nil }
    return TypedOperandPair(left: left, right: right)
  }

  private func resolvePairTypedByFirst(
    _ first: ParsedExpression, _ second: ParsedExpression, context: inout ExpressionContext
  ) -> TypedOperandPair? {
    guard let first = resolveExpression(first, expected: nil, context: &context),
      let second = resolveExpression(second, expected: first.type, context: &context),
      types.requireType(second.type, equals: first.type, span: second.span)
    else { return nil }
    return TypedOperandPair(left: first, right: second)
  }

  private func resolvePairTypedBySecond(
    _ first: ParsedExpression, _ second: ParsedExpression, context: inout ExpressionContext
  ) -> TypedOperandPair? {
    guard let second = resolveExpression(second, expected: nil, context: &context),
      let first = resolveExpression(first, expected: second.type, context: &context),
      types.requireType(first.type, equals: second.type, span: first.span)
    else { return nil }
    return TypedOperandPair(left: first, right: second)
  }
}

struct TypedOperandPair {
  let left: TypedExpression
  let right: TypedExpression
}
