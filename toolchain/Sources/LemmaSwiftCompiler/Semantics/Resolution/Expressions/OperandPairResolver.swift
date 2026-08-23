// Decides how the two operands of a binary operator agree on a single type. Each operator
// category in BinaryOperatorResolver.swift picks one of these three rules and then only has to
// name its typed operator. The rules differ in how much they demand: booleans on both sides, any
// matching type, or matching bounded integers.

extension ExpressionResolver {
  /// The logical connectives demand Bool on both sides. The expected type is checked between the
  /// two operands and the two operand types, not before them, so a `1 && 2` still reports its
  /// operands first.
  func resolveBooleanPair(
    _ node: ParsedBinaryExpression,
    expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TypedOperandPair? {
    guard let typedLeft = resolveExpression(node.left, expected: .boolean, context: &context),
      let typedRight = resolveExpression(node.right, expected: .boolean, context: &context),
      types.requireExpected(.boolean, expected: expected, span: node.span),
      types.requireType(typedLeft.type, equals: .boolean, span: typedLeft.span),
      types.requireType(typedRight.type, equals: .boolean, span: typedRight.span)
    else { return nil }
    return TypedOperandPair(left: typedLeft, right: typedRight)
  }

  /// Equality accepts any two operands of the same type. An untyped integer literal takes
  /// its type from the other side, so `x == 0` works whatever width `x` has.
  func resolveComparablePair(
    _ left: ParsedExpression,
    _ right: ParsedExpression,
    context: inout ExpressionContext
  ) -> TypedOperandPair? {
    if left.needsExpectedType, !right.needsExpectedType {
      guard let typedRight = resolveExpression(right, expected: nil, context: &context),
        let typedLeft = resolveExpression(left, expected: typedRight.type, context: &context),
        types.requireType(typedLeft.type, equals: typedRight.type, span: typedLeft.span)
      else { return nil }
      return TypedOperandPair(left: typedLeft, right: typedRight)
    }
    guard let typedLeft = resolveExpression(left, expected: nil, context: &context),
      let typedRight = resolveExpression(right, expected: typedLeft.type, context: &context),
      types.requireType(typedRight.type, equals: typedLeft.type, span: typedRight.span)
    else { return nil }
    return TypedOperandPair(left: typedLeft, right: typedRight)
  }

  /// Arithmetic and ordered comparison additionally require both operands to be bounded integers
  /// of the same width. Which operand decides that width depends on what the caller supplied:
  /// an expected integer type wins, otherwise a bare literal defers to its non-literal partner.
  func resolveIntegerPair(
    _ left: ParsedExpression,
    _ right: ParsedExpression,
    expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TypedOperandPair? {
    if let expected {
      return resolveIntegerPair(left, right, matching: expected, context: &context)
    }
    if left.isIntegerLiteral, !right.isIntegerLiteral {
      return resolveIntegerPairTypedByRight(left, right, context: &context)
    }
    return resolveIntegerPairTypedByLeft(left, right, context: &context)
  }

  /// The caller already knows the width it wants, so both operands are pushed into it. A
  /// non-integer expected type fails silently here: the mismatch it came from is already reported.
  private func resolveIntegerPair(
    _ left: ParsedExpression,
    _ right: ParsedExpression,
    matching expected: SemanticType,
    context: inout ExpressionContext
  ) -> TypedOperandPair? {
    guard expected.isInteger,
      let typedLeft = resolveExpression(left, expected: expected, context: &context),
      let typedRight = resolveExpression(right, expected: expected, context: &context),
      types.requireType(typedLeft.type, equals: expected, span: typedLeft.span),
      types.requireType(typedRight.type, equals: expected, span: typedRight.span)
    else { return nil }
    return TypedOperandPair(left: typedLeft, right: typedRight)
  }

  private func resolveIntegerPairTypedByRight(
    _ left: ParsedExpression,
    _ right: ParsedExpression,
    context: inout ExpressionContext
  ) -> TypedOperandPair? {
    guard let typedRight = resolveExpression(right, expected: nil, context: &context),
      typedRight.type.isInteger,
      let typedLeft = resolveExpression(left, expected: typedRight.type, context: &context)
    else {
      reportIntegerOperandsRequired(at: left.span)
      return nil
    }
    return TypedOperandPair(left: typedLeft, right: typedRight)
  }

  private func resolveIntegerPairTypedByLeft(
    _ left: ParsedExpression,
    _ right: ParsedExpression,
    context: inout ExpressionContext
  ) -> TypedOperandPair? {
    guard let typedLeft = resolveExpression(left, expected: nil, context: &context),
      typedLeft.type.isInteger,
      let typedRight = resolveExpression(right, expected: typedLeft.type, context: &context),
      types.requireType(typedRight.type, equals: typedLeft.type, span: typedRight.span)
    else {
      reportIntegerOperandsRequired(at: left.span)
      return nil
    }
    return TypedOperandPair(left: typedLeft, right: typedRight)
  }

  /// Anchored on the parsed left operand, never on the operator: the left operand is what sets
  /// the expected type for the pair, so that is the span the reader has to look at.
  private func reportIntegerOperandsRequired(at span: SourceSpan) {
    sink.diagnostic(
      code: "semantic.integer.required",
      message: "Arithmetic and ordered comparison require matching bounded integer operands.",
      span: span
    )
  }
}

/// Two operands that have been resolved and proved to share one type.
struct TypedOperandPair {
  let left: TypedExpression
  let right: TypedExpression
}
