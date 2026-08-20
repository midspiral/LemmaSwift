// The binary-operator half of expression resolution: one switch over the operator categories the
// verification subset accepts, dispatching to a named rule per category. Kept as a switch because
// that is what a reader can scan. How a pair of operands agrees on a type is a separate concern
// and lives in OperandPairResolver.swift.

extension ExpressionResolver {
  func resolveBinary(
    _ operation: String,
    left: ParsedExpression,
    right: ParsedExpression,
    span: SourceSpan,
    expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TypedExpression? {
    let node = ParsedBinaryExpression(operation: operation, left: left, right: right, span: span)
    switch operation {
    case "&&", "||", "==>", "<==>":
      return resolveLogicalConnective(node, expected: expected, context: &context)
    case "==", "!=", "===", "!==":
      return resolveEquality(node, expected: expected, context: &context)
    case "<", "<=", ">", ">=":
      return resolveOrderedComparison(node, expected: expected, context: &context)
    case "+", "-", "*", "/", "%":
      return resolveArithmetic(node, expected: expected, context: &context)
    case "&", "<<":
      return resolveBitwise(node, expected: expected, context: &context)
    default:
      sink.diagnostic(
        code: "semantic.binary.unsupported",
        message: "Binary operator '\(operation)' is unsupported.",
        span: span
      )
      return nil
    }
  }

  /// `==>` and `<==>` are specification-only connectives. The gate stays ahead of operand
  /// resolution so a misplaced implication reports where it may be written and nothing else.
  private func resolveLogicalConnective(
    _ node: ParsedBinaryExpression,
    expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TypedExpression? {
    if isContractOnlyConnective(node.operation), !context.inContract {
      sink.diagnostic(
        code: "semantic.operator.contract-only",
        message: "Operator '\(node.operation)' is available only in contracts.",
        span: node.span
      )
      return nil
    }
    guard let pair = resolveBooleanPair(node, expected: expected, context: &context) else {
      return nil
    }
    return booleanResult(connective(for: node.operation), pair: pair, span: node.span)
  }

  private func isContractOnlyConnective(_ operation: String) -> Bool {
    operation == "==>" || operation == "<==>"
  }

  private func connective(for operation: String) -> TypedBinaryOperator {
    switch operation {
    case "&&": .logicalAnd
    case "||": .logicalOr
    case "==>": .implies
    default: .equivalent
    }
  }

  /// `===` and `!==` compare references, which the executable scalar subset has no meaning for;
  /// they survive only inside contracts, where nothing is executed.
  private func resolveEquality(
    _ node: ParsedBinaryExpression,
    expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TypedExpression? {
    if isIdentityOperator(node.operation), !context.inContract {
      sink.diagnostic(
        code: "semantic.operator.identity",
        message: "Identity operators are unsupported in executable scalar bodies.",
        span: node.span
      )
      return nil
    }
    guard let pair = resolveComparablePair(node.left, node.right, context: &context),
      isFaithfullyComparable(pair.left.type, span: node.span),
      types.requireExpected(.boolean, expected: expected, span: node.span)
    else { return nil }
    let typedOperator: TypedBinaryOperator = isNegatedEquality(node.operation) ? .notEqual : .equal
    return booleanResult(typedOperator, pair: pair, span: node.span)
  }

  private func isIdentityOperator(_ operation: String) -> Bool {
    operation == "===" || operation == "!=="
  }

  private func isNegatedEquality(_ operation: String) -> Bool {
    operation == "!=" || operation == "!=="
  }

  /// Ordering is defined only over the bounded integers, and never inherits the expected type:
  /// the result is a Bool, so there is no integer context to push down into the operands.
  private func resolveOrderedComparison(
    _ node: ParsedBinaryExpression,
    expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TypedExpression? {
    guard let pair = resolveIntegerPair(node.left, node.right, expected: nil, context: &context),
      types.requireExpected(.boolean, expected: expected, span: node.span)
    else { return nil }
    return booleanResult(ordering(for: node.operation), pair: pair, span: node.span)
  }

  private func ordering(for operation: String) -> TypedBinaryOperator {
    switch operation {
    case "<": .lessThan
    case "<=": .lessThanOrEqual
    case ">": .greaterThan
    default: .greaterThanOrEqual
    }
  }

  /// Arithmetic keeps the operand type as its result type, so an integer expected type is pushed
  /// down into both operands. Every arithmetic node carries an overflow obligation for the
  /// backend; `/` and `%` additionally carry a non-zero obligation on the divisor.
  private func resolveArithmetic(
    _ node: ParsedBinaryExpression,
    expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TypedExpression? {
    let expectedInteger = expected?.isInteger == true ? expected : nil
    guard let pair = resolveIntegerPair(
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
  private func resolveBitwise(
    _ node: ParsedBinaryExpression,
    expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TypedExpression? {
    let expectedInteger = expected?.isInteger == true ? expected : nil
    guard let pair = resolveIntegerPair(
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

  /// Every boolean-valued binary operator builds the same node: no proof obligation on either
  /// side, result type `.boolean`.
  private func booleanResult(
    _ typedOperator: TypedBinaryOperator,
    pair: TypedOperandPair,
    span: SourceSpan
  ) -> TypedExpression {
    TypedExpression(
      kind: .binary(
        operator: typedOperator,
        left: pair.left,
        right: pair.right,
        requiresOverflowCheck: false,
        requiresNonZeroCheck: false
      ),
      type: .boolean,
      span: span
    )
  }
}

/// The parsed pieces of one binary expression, grouped so each category rule takes the node
/// instead of four positional arguments that are easy to transpose.
struct ParsedBinaryExpression {
  let operation: String
  let left: ParsedExpression
  let right: ParsedExpression
  let span: SourceSpan
}


extension ExpressionResolver {
  /// Dafny compares structurally; Swift compares with whatever `Equatable` conformance the author
  /// wrote. Where those can disagree the comparison is refused, because emitting `==` anyway would
  /// prove things about the program that are not true of it.
  fileprivate func isFaithfullyComparable(_ type: SemanticType, span: SourceSpan) -> Bool {
    guard case .unfaithful(let reason) = StructuralEquality.verdict(for: type, nominals: nominals)
    else { return true }
    sink.diagnostic(
      code: "semantic.equality.unfaithful",
      message:
        "'\(type.displayName)' cannot be compared here: \(reason). Compare the fields that "
        + "matter instead.",
      span: span
    )
    return false
  }
}
