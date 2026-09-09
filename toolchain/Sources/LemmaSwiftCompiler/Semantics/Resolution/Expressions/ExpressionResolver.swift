struct ExpressionResolver {
  let sink: DiagnosticSink
  let types: SemanticTypeResolver
  let callables: CallableTable
  let nominals: NominalTable
  let bindings: CompilerBindingIndex
  let textProfile: VerificationTextProfile

  /// SourceKit supplies source-expression types; contextual inference remains for `//@` syntax.
  func resolveExpression(
    _ expression: ParsedExpression, expected: SemanticType?, context: inout ExpressionContext
  ) -> TypedExpression? {
    let compilerType = bindings.specifications.contains(expression.span) ? nil
      : bindings.expressionType(at: expression.span).flatMap {
        types.resolveCompilerType($0, genericParameters: context.genericParameters)
      }
    guard let value = resolveUncoerced(
      expression, expected: compilerType ?? expected, context: &context) else { return nil }
    return types.coerceToExpected(value, expected: expected)
  }

  private func resolveUncoerced(
    _ expression: ParsedExpression, expected: SemanticType?, context: inout ExpressionContext
  ) -> TypedExpression? {
    switch expression {
    case .boolean(let value, let span):
      guard types.requireExpected(.boolean, expected: expected, span: span) else { return nil }
      return TypedExpression(kind: .booleanLiteral(value), type: .boolean, span: span)
    case .integer(let value, let span):
      return resolveIntegerLiteral(value, span: span, expected: expected)
    case .nilLiteral(let span): return resolveNilLiteral(span: span, expected: expected)
    case .identifier(let name, let span):
      return resolveIdentifier(name, span: span, expected: expected, context: &context)
    case .result(let span):
      return resolveResult(span: span, expected: expected, context: &context)
    case .unsupported(let reason, let span):
      return sink.reject(code: "semantic.expression.unsupported", message: reason, span: span)
    case .sequence(let values, let span):
      return resolveSequenceLiteral(values, span: span, expected: expected, context: &context)
    case .unary(let operation, let value, let span):
      return resolveUnary(
        operation, operand: value, span: span, expected: expected, context: &context)
    case .binary(let operation, let left, let right, let span):
      return resolveBinary(
        operation, left: left, right: right, span: span, expected: expected, context: &context)
    case .member(let base, let member, let span):
      return resolveMemberAccess(
        base: base, member: member, span: span, expected: expected, context: &context)
    case .subscriptAccess(let base, let index, let span):
      return resolveSubscriptAccess(
        sequence: base, index: index, span: span, expected: expected, context: &context)
    case .string(let value, let span):
      return resolveStringLiteral(value, span: span, expected: expected)
    case .interpolation(let segments, let span):
      return resolveInterpolation(segments, span: span, expected: expected, context: &context)
    case .implicitMember(let member, let span):
      return resolveImplicitEnumCase(member, span: span, expected: expected)
    case .closure(_, _, let span):
      return sink.reject(
        code: "semantic.expression.unimplemented",
        message: "A closure is not supported yet.", span: span)
    case .dictionaryLiteral(let entries, let span):
      return resolveDictionaryLiteral(entries, span: span, expected: expected, context: &context)
    case .conditional(let condition, let thenValue, let elseValue, let span):
      return resolveConditional(
        condition: condition, thenValue: thenValue, elseValue: elseValue,
        span: span, expected: expected, context: &context)
    case .quantifier(let quantifier, let binder, let binderType, let body, let span):
      return resolveQuantifier(
        quantifier, binder: binder, binderType: binderType, body: body,
        span: span, expected: expected, context: &context)
    case .call(let callee, let arguments, let span):
      return resolveCall(
        callee: callee, arguments: arguments, span: span,
        expected: expected, context: &context)
    }
  }

  private func resolveIdentifier(
    _ name: String, span: SourceSpan, expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TypedExpression? {
    if let binding = context.bindings[name] {
      guard types.requireExpected(binding.type, expected: expected, span: span) else { return nil }
      return TypedExpression(kind: .identifier(name), type: binding.type, span: span)
    }
    if let value = resolveImplicitSelfValue(
      name, span: span, expected: expected, context: &context) { return value }
    return sink.reject(
      code: "semantic.name.unresolved",
      message: "Cannot resolve name '\(name)' in this lexical scope.", span: span)
  }

  private func resolveResult(
    span: SourceSpan, expected: SemanticType?, context: inout ExpressionContext
  ) -> TypedExpression? {
    guard context.permitsResult else {
      return sink.reject(
        code: "semantic.result.unavailable",
        message: "\\result is only available in an ensures contract.", span: span)
    }
    guard context.returnType != .void else {
      return sink.reject(
        code: "semantic.result.void",
        message: "\\result is unavailable for a Void function.", span: span)
    }
    guard types.requireExpected(context.returnType, expected: expected, span: span) else { return nil }
    return TypedExpression(kind: .result, type: context.returnType, span: span)
  }

  func resolveConditional(
    condition: ParsedExpression, thenValue: ParsedExpression, elseValue: ParsedExpression,
    span: SourceSpan, expected: SemanticType?, context: inout ExpressionContext
  ) -> TypedExpression? {
    guard let condition = resolveExpression(condition, expected: .boolean, context: &context),
      let thenValue = resolveExpression(thenValue, expected: expected, context: &context),
      let elseValue = resolveExpression(
        elseValue, expected: expected ?? thenValue.type, context: &context),
      types.requireType(elseValue.type, equals: thenValue.type, span: elseValue.span)
    else { return nil }
    return TypedExpression(
      kind: .conditional(
        condition: condition, thenValue: thenValue, elseValue: elseValue),
      type: thenValue.type, span: span)
  }
}
