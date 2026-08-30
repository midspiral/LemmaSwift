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

extension ExpressionResolver {
  /// `+` is integer addition or text concatenation, decided by the operands. The left operand is
  /// resolved once: a `String` selects concatenation and requires a `String` right operand, and
  /// anything else re-enters the integer rule unchanged. Concatenation is exact on the asciiNoCR
  /// domain — the only ASCII cluster merge is CR followed by LF, and CR is excluded — so
  /// `(s1 + s2).count == s1.count + s2.count` holds and Dafny's sequence `+` is the true model.
  func resolveAddition(
    _ node: ParsedBinaryExpression,
    expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TypedExpression? {
    let expectedLeft: SemanticType? =
      expected == .string ? .string : (expected?.isInteger == true ? expected : nil)
    guard let left = resolveExpression(node.left, expected: expectedLeft, context: &context)
    else { return nil }
    guard left.type == .string else {
      return resolveArithmetic(node, expected: expected, context: &context)
    }
    guard
      let right = resolveExpression(node.right, expected: .string, context: &context),
      types.requireType(right.type, equals: .string, span: right.span),
      types.requireExpected(.string, expected: expected, span: node.span)
    else { return nil }
    return TypedExpression(
      kind: .text(.concat, operands: [left, right]),
      type: .string,
      span: node.span
    )
  }
}
