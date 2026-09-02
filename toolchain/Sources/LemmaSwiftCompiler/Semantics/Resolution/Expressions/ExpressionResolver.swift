// Resolves one parsed expression into a typed expression, checking it against the type the
// surrounding code expects. This is the recursive dispatch table; each form with a substantial
// rule lives in a focused sibling resolver.

struct ExpressionResolver {
  let sink: DiagnosticSink
  let types: SemanticTypeResolver
  let callables: CallableTable
  let nominals: NominalTable
  /// The text model every string rule answers to: which literals are admitted, and whether
  /// `==`, `.count`, and the affix queries mean in Dafny what they mean in Swift.
  let textProfile: VerificationTextProfile

  /// `expected` is the type context flowing down from the caller. It is what lets an integer
  /// literal adopt a UInt8 parameter's type, and what makes a bare `nil` an error.
  func resolveExpression(
    _ expression: ParsedExpression,
    expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TypedExpression? {
    guard
      let resolved = resolveUncoercedExpression(
        expression,
        expected: expected,
        context: &context
      )
    else { return nil }
    return types.coerceToExpected(resolved, expected: expected)
  }

  /// Individual expression rules construct the value their syntax denotes. The outer resolver
  /// then makes any contextual optional promotion explicit in one place.
  private func resolveUncoercedExpression(
    _ expression: ParsedExpression,
    expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TypedExpression? {
    switch expression {
    case .boolean(let value, let span):
      guard types.requireExpected(.boolean, expected: expected, span: span) else { return nil }
      return TypedExpression(kind: .booleanLiteral(value), type: .boolean, span: span)
    case .integer(let value, let span):
      return resolveIntegerLiteral(value, span: span, expected: expected)
    case .nilLiteral(let span):
      return resolveNilLiteral(span: span, expected: expected)
    case .identifier(let name, let span):
      return resolveIdentifier(name, span: span, expected: expected, context: &context)
    case .result(let span):
      return resolveResult(span: span, expected: expected, context: &context)
    case .unsupported(let reason, let span):
      sink.diagnostic(code: "semantic.expression.unsupported", message: reason, span: span)
      return nil
    case .sequence(let elements, let span):
      return resolveSequenceLiteral(elements, span: span, expected: expected, context: &context)
    case .unary(let operation, let operand, let span):
      return resolveUnary(
        operation, operand: operand, span: span, expected: expected, context: &context)
    case .binary(let operation, let left, let right, let span):
      return resolveBinary(
        operation, left: left, right: right, span: span, expected: expected, context: &context)
    case .member(let base, let member, let span):
      return resolveMemberAccess(
        base: base, member: member, span: span, expected: expected, context: &context)
    case .subscriptAccess(let sequence, let index, let span):
      return resolveSubscriptAccess(
        sequence: sequence, index: index, span: span, expected: expected, context: &context)
    case .string(let value, let span):
      return resolveStringLiteral(value, span: span, expected: expected)
    case .interpolation(let segments, let span):
      return resolveInterpolation(segments, span: span, expected: expected, context: &context)
    case .implicitMember(let member, let span):
      return resolveImplicitEnumCase(member, span: span, expected: expected)
    case .closure(_, _, let span):
      return unimplemented("A closure", span: span)
    case .dictionaryLiteral(let entries, let span):
      return resolveDictionaryLiteral(entries, span: span, expected: expected, context: &context)
    case .conditional(let condition, let thenValue, let elseValue, let span):
      return resolveConditional(
        condition: condition, thenValue: thenValue, elseValue: elseValue,
        span: span, expected: expected, context: &context)

    case .quantifier(let quantifier, let binder, let binderType, let body, let span):
      return resolveQuantifier(
        quantifier,
        binder: binder,
        binderType: binderType,
        body: body,
        span: span,
        expected: expected,
        context: &context
      )
    case .call(let callee, let arguments, let span):
      return resolveCall(
        callee: callee,
        arguments: arguments,
        span: span,
        expected: expected,
        context: &context
      )
    }
  }

  /// A name first resolves in the enclosing lexical scope, then through implicit `self`. The
  /// resolver never invents a binding, so an unknown name is a hard failure rather than a fresh
  /// type variable.
  private func resolveIdentifier(
    _ name: String,
    span: SourceSpan,
    expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TypedExpression? {
    if let binding = context.bindings[name] {
      guard types.requireExpected(binding.type, expected: expected, span: span) else { return nil }
      return TypedExpression(kind: .identifier(name), type: binding.type, span: span)
    }
    if let implicitSelfValue = resolveImplicitSelfValue(
      name,
      span: span,
      expected: expected,
      context: &context
    ) {
      return implicitSelfValue
    }
    sink.diagnostic(
      code: "semantic.name.unresolved",
      message: "Cannot resolve name '\(name)' in this lexical scope.",
      span: span
    )
    return nil
  }

  /// `\result` names the value being returned, so it only exists where there is one: inside an
  /// ensures contract, on a function that returns something.
  private func resolveResult(
    span: SourceSpan,
    expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TypedExpression? {
    guard context.permitsResult else {
      sink.diagnostic(
        code: "semantic.result.unavailable",
        message: "\\result is only available in an ensures contract.",
        span: span
      )
      return nil
    }
    guard context.returnType != .void else {
      sink.diagnostic(
        code: "semantic.result.void",
        message: "\\result is unavailable for a Void function.",
        span: span
      )
      return nil
    }
    guard types.requireExpected(context.returnType, expected: expected, span: span) else {
      return nil
    }
    return TypedExpression(kind: .result, type: context.returnType, span: span)
  }

  /// A form the IR can carry and this stage cannot yet resolve.
  private func unimplemented(_ description: String, span: SourceSpan) -> TypedExpression? {
    sink.diagnostic(
      code: "semantic.expression.unimplemented",
      message: "\(description) is not supported yet.",
      span: span
    )
    return nil
  }
}


extension ExpressionResolver {
  /// `condition ? thenValue : elseValue`: one value selected by a Bool. The branches agree on
  /// one type — the then-branch resolves under the caller's expected type, and the else-branch
  /// under that same expectation or, failing one, under whatever the then-branch settled on, so
  /// a literal in either arm inherits its context (`flag ? x : 0`). Selection itself carries no
  /// proof obligation: choosing between two already-checked values cannot trap.
  func resolveConditional(
    condition: ParsedExpression,
    thenValue: ParsedExpression,
    elseValue: ParsedExpression,
    span: SourceSpan,
    expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TypedExpression? {
    guard let typedCondition = resolveExpression(condition, expected: .boolean, context: &context)
    else { return nil }
    guard let typedThen = resolveExpression(thenValue, expected: expected, context: &context)
    else { return nil }
    guard
      let typedElse = resolveExpression(
        elseValue, expected: expected ?? typedThen.type, context: &context),
      types.requireType(typedElse.type, equals: typedThen.type, span: typedElse.span)
    else { return nil }
    return TypedExpression(
      kind: .conditional(
        condition: typedCondition, thenValue: typedThen, elseValue: typedElse),
      type: typedThen.type,
      span: span
    )
  }
}
