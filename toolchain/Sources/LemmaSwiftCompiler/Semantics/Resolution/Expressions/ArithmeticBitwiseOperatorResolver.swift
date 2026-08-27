// Integer-result binary rules. These operators share expected-type propagation, while their proof
// obligations remain explicit in the nodes handed to verification lowering.

extension ExpressionResolver {
  /// Arithmetic keeps the operand type as its result type, so an integer expected type is pushed
  /// down into both operands. Every arithmetic node carries an overflow obligation for the
  /// backend; `/` and `%` additionally carry a non-zero obligation on the divisor.
  func resolveArithmetic(
    _ node: ParsedBinaryExpression,
    expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TypedExpression? {
    let contextualType = types.optionalInjectionSourceType(for: expected)
    let expectedInteger = contextualType?.isInteger == true ? contextualType : nil
    guard
      let pair = resolveIntegerPair(
        node.left,
        node.right,
        expected: expectedInteger,
        context: &context
      ), types.requireExpected(pair.left.type, expected: expected, span: node.span)
    else { return nil }
    return TypedExpression(
      kind: .binary(
        operator: arithmetic(for: node.operation),
        left: pair.left,
        right: pair.right,
        requiresOverflowCheck: true,
        requiresNonZeroCheck: dividesByRightOperand(node.operation)
      ),
      type: pair.left.type,
      span: node.span
    )
  }

  private func arithmetic(for operation: String) -> TypedBinaryOperator {
    switch operation {
    case "+": .add
    case "-": .subtract
    case "*": .multiply
    case "/": .divide
    default: .remainder
    }
  }

  private func dividesByRightOperand(_ operation: String) -> Bool {
    operation == "/" || operation == "%"
  }

  /// Fixed-width bit operations keep the operand type and bit width. The backend models the
  /// bit pattern exactly; left shift deliberately admits only a nonnegative amount below that
  /// width, expressed as a generated helper precondition rather than silently changing Swift's
  /// behavior for negative or oversized shifts.
  func resolveBitwise(
    _ node: ParsedBinaryExpression,
    expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TypedExpression? {
    let contextualType = types.optionalInjectionSourceType(for: expected)
    let expectedInteger = contextualType?.isInteger == true ? contextualType : nil
    guard
      let pair = resolveIntegerPair(
        node.left,
        node.right,
        expected: expectedInteger,
        context: &context
      ), types.requireExpected(pair.left.type, expected: expected, span: node.span)
    else { return nil }
    return TypedExpression(
      kind: .binary(
        operator: node.operation == "&" ? .bitwiseAnd : .shiftLeft,
        left: pair.left,
        right: pair.right,
        requiresOverflowCheck: false,
        requiresNonZeroCheck: false
      ),
      type: pair.left.type,
      span: node.span
    )
  }
}
