extension CompilerBindingPlanBuilder {
  mutating func recordExpression(
    _ expression: ParsedExpression,
    context: CompilerBindingContext,
    resultReason: CompilerBindingQueryReason
  ) {
    switch expression {
    case .boolean, .integer, .unsupported:
      return

    case .nilLiteral(let span):
      recordResultType(
        at: span,
        reason: .contextualLiteralType,
        writtenName: "nil",
        context: context
      )

    case .identifier(let name, let span):
      recordQuery(
        kind: .cursorInfo,
        reason: .valueReference,
        span: span,
        writtenName: name,
        context: context
      )
      recordResultType(at: span, reason: resultReason, writtenName: name, context: context)

    case .result(let span):
      recordQuery(
        kind: .cursorInfo,
        reason: .valueReference,
        span: span,
        writtenName: "result",
        context: context
      )
      recordResultType(at: span, reason: resultReason, writtenName: "result", context: context)

    case .sequence(let elements, let span):
      elements.forEach {
        recordExpression($0, context: context, resultReason: .expressionResultType)
      }
      recordResultType(at: span, reason: .collectionLiteralType, writtenName: nil, context: context)

    case .unary(let operation, let operand, let span):
      recordExpression(operand, context: context, resultReason: .expressionResultType)
      recordOperator(operation, span: span, context: context)
      recordResultType(at: span, reason: resultReason, writtenName: operation, context: context)

    case .binary(let operation, let left, let right, let span):
      recordExpression(left, context: context, resultReason: .expressionResultType)
      recordExpression(right, context: context, resultReason: .expressionResultType)
      recordOperator(operation, span: span, context: context)
      recordResultType(at: span, reason: resultReason, writtenName: operation, context: context)

    case .member(let base, let member, let span):
      recordExpression(base, context: context, resultReason: .expressionResultType)
      recordQuery(
        kind: .cursorInfo,
        reason: .memberTarget,
        span: span,
        writtenName: member,
        context: context
      )
      recordResultType(at: span, reason: resultReason, writtenName: member, context: context)

    case .subscriptAccess(let base, let index, let span):
      recordExpression(base, context: context, resultReason: .expressionResultType)
      recordExpression(index, context: context, resultReason: .expressionResultType)
      recordQuery(
        kind: .cursorInfo,
        reason: .memberTarget,
        span: span,
        writtenName: "subscript",
        context: context
      )
      recordResultType(at: span, reason: resultReason, writtenName: "subscript", context: context)

    case .call(let callee, let arguments, let span):
      recordCallTarget(callee, context: context)
      recordExpression(callee, context: context, resultReason: .expressionResultType)
      arguments.forEach {
        recordExpression($0.value, context: context, resultReason: .expressionResultType)
      }
      recordResultType(
        at: span,
        reason: resultReason,
        writtenName: expressionHint(callee),
        context: context
      )

    case .string(_, let span):
      recordResultType(
        at: span,
        reason: .contextualLiteralType,
        writtenName: "String",
        context: context
      )

    case .interpolation(let segments, let span):
      for segment in segments {
        if case .expression(let nested) = segment {
          recordExpression(nested, context: context, resultReason: .expressionResultType)
        }
      }
      recordResultType(at: span, reason: resultReason, writtenName: "String", context: context)

    case .implicitMember(let member, let span):
      recordQuery(
        kind: .cursorInfo,
        reason: .memberTarget,
        span: span,
        writtenName: member,
        context: context
      )
      recordResultType(
        at: span,
        reason: .contextualLiteralType,
        writtenName: member,
        context: context
      )

    case .closure(_, let body, let span):
      recordExpression(body, context: context, resultReason: .expressionResultType)
      recordResultType(at: span, reason: .closureType, writtenName: nil, context: context)

    case .dictionaryLiteral(let entries, let span):
      for entry in entries {
        recordExpression(entry.key, context: context, resultReason: .expressionResultType)
        recordExpression(entry.value, context: context, resultReason: .expressionResultType)
      }
      recordResultType(at: span, reason: .collectionLiteralType, writtenName: nil, context: context)

    case .conditional(let condition, let thenValue, let elseValue, let span):
      recordExpression(condition, context: context, resultReason: .expressionResultType)
      recordExpression(thenValue, context: context, resultReason: .expressionResultType)
      recordExpression(elseValue, context: context, resultReason: .expressionResultType)
      recordResultType(at: span, reason: resultReason, writtenName: nil, context: context)

    case .quantifier(_, _, _, let body, let span):
      recordExpression(body, context: context, resultReason: .expressionResultType)
      recordResultType(at: span, reason: resultReason, writtenName: nil, context: context)
    }
  }

  private mutating func recordResultType(
    at span: SourceSpan,
    reason: CompilerBindingQueryReason,
    writtenName: String?,
    context: CompilerBindingContext
  ) {
    recordQuery(
      kind: .expressionType,
      reason: reason,
      span: span,
      writtenName: writtenName,
      context: context
    )
  }

  private mutating func recordOperator(
    _ operation: String,
    span: SourceSpan,
    context: CompilerBindingContext
  ) {
    recordQuery(
      kind: .cursorInfo,
      reason: .operatorTarget,
      span: span,
      writtenName: operation,
      context: context
    )
  }

  private mutating func recordCallTarget(
    _ callee: ParsedExpression,
    context: CompilerBindingContext
  ) {
    recordQuery(
      kind: .cursorInfo,
      reason: .callTarget,
      span: callee.span,
      writtenName: expressionHint(callee),
      context: context
    )
  }
}

private func expressionHint(_ expression: ParsedExpression) -> String? {
  switch expression {
  case .identifier(let name, _): return name
  case .member(_, let member, _): return member
  case .implicitMember(let member, _): return member
  case .unary(let operation, _, _), .binary(let operation, _, _, _): return operation
  default: return nil
  }
}
