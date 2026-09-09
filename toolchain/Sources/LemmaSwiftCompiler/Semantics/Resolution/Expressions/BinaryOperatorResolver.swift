extension ExpressionResolver {
  func resolveBinary(
    _ operation: String, left: ParsedExpression, right: ParsedExpression,
    span: SourceSpan, expected: SemanticType?, context: inout ExpressionContext
  ) -> TypedExpression? {
    let node = ParsedBinaryExpression(operation: operation, left: left, right: right, span: span)
    switch operation {
    case "&&", "||", "==>", "<==>":
      return resolveLogical(node, expected: expected, context: &context)
    case "==", "!=", "===", "!==":
      return resolveEquality(node, expected: expected, context: &context)
    case "<", "<=", ">", ">=":
      return resolveOrdering(node, expected: expected, context: &context)
    case "+": return resolveAddition(node, expected: expected, context: &context)
    case "-", "*", "/", "%":
      return resolveArithmetic(node, expected: expected, context: &context)
    case "&", "<<": return resolveBitwise(node, expected: expected, context: &context)
    default:
      return sink.reject(
        code: "semantic.binary.unsupported",
        message: "Binary operator '\(operation)' is unsupported.", span: span)
    }
  }

  private func resolveLogical(
    _ node: ParsedBinaryExpression, expected: SemanticType?, context: inout ExpressionContext
  ) -> TypedExpression? {
    if ["==>", "<==>"].contains(node.operation), !context.inContract {
      return sink.reject(
        code: "semantic.operator.contract-only",
        message: "Operator '\(node.operation)' is available only in contracts.", span: node.span)
    }
    guard let pair = resolveBooleanPair(node, expected: expected, context: &context) else {
      return nil
    }
    let operation: TypedBinaryOperator = switch node.operation {
    case "&&": .logicalAnd
    case "||": .logicalOr
    case "==>": .implies
    default: .equivalent
    }
    return booleanResult(operation, pair: pair, span: node.span)
  }

  private func resolveEquality(
    _ node: ParsedBinaryExpression, expected: SemanticType?, context: inout ExpressionContext
  ) -> TypedExpression? {
    let identity = ["===", "!=="].contains(node.operation)
    if identity, !context.inContract {
      return sink.reject(
        code: "semantic.operator.identity",
        message: "Identity operators are unsupported in executable scalar bodies.", span: node.span)
    }
    guard let pair = resolveComparablePair(node.left, node.right, context: &context),
      types.requireExpected(.boolean, expected: expected, span: node.span) else { return nil }
    let negated = ["!=", "!=="].contains(node.operation)
    if [.string, .character].contains(pair.left.type),
      textProfile.stringEquality == .canonicalNormalization
    {
      return canonicalTextEquality(pair.left, pair.right, negated: negated, span: node.span)
    }
    guard comparesToNil(pair) || isFaithfullyComparable(pair.left.type, span: node.span) else {
      return nil
    }
    return booleanResult(negated ? .notEqual : .equal, pair: pair, span: node.span)
  }

  private func comparesToNil(_ pair: TypedOperandPair) -> Bool {
    if case .nilLiteral = pair.left.kind { return true }
    if case .nilLiteral = pair.right.kind { return true }
    return false
  }

  private func resolveOrdering(
    _ node: ParsedBinaryExpression, expected: SemanticType?, context: inout ExpressionContext
  ) -> TypedExpression? {
    guard let pair = resolveIntegerPair(node.left, node.right, expected: nil, context: &context),
      types.requireExpected(.boolean, expected: expected, span: node.span) else { return nil }
    let operation: TypedBinaryOperator = switch node.operation {
    case "<": .lessThan
    case "<=": .lessThanOrEqual
    case ">": .greaterThan
    default: .greaterThanOrEqual
    }
    return booleanResult(operation, pair: pair, span: node.span)
  }

  private func booleanResult(
    _ operation: TypedBinaryOperator, pair: TypedOperandPair, span: SourceSpan
  ) -> TypedExpression {
    TypedExpression(
      kind: .binary(
        operator: operation, left: pair.left, right: pair.right,
        requiresOverflowCheck: false, requiresNonZeroCheck: false),
      type: .boolean, span: span)
  }

  fileprivate func isFaithfullyComparable(_ type: SemanticType, span: SourceSpan) -> Bool {
    guard case .unfaithful(let reason) = StructuralEquality.verdict(
      for: type, nominals: nominals, textProfile: textProfile) else { return true }
    return sink.fail(
      code: "semantic.equality.unfaithful",
      message: "'\(type.displayName)' cannot be compared here: \(reason). Compare the fields "
        + "that matter instead.", span: span)
  }
}

struct ParsedBinaryExpression {
  let operation: String
  let left: ParsedExpression
  let right: ParsedExpression
  let span: SourceSpan
}
