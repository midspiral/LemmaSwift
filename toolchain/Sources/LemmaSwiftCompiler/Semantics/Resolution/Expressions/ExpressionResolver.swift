// Resolves one parsed expression into a typed expression, checking it against the type the
// surrounding code expects. This is the recursive heart of the resolve stage; the switch below is
// the table of contents, and every form with a rule worth a name lives in a sibling file:
// LiteralExpressionResolver, UnaryOperatorResolver, BinaryOperatorResolver, SequenceAccessResolver.

struct ExpressionResolver {
  let sink: DiagnosticSink
  let types: SemanticTypeResolver

  /// `expected` is the type context flowing down from the caller. It is what lets an integer
  /// literal adopt a UInt8 parameter's type, and what makes a bare `nil` an error.
  ///
  /// The switch stays whole even though it is long: every arm is one call, so it is already a
  /// table of the expression grammar, and splitting it would only hide which forms exist.
  func resolveExpression(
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
    case .call(_, _, let span):
      sink.diagnostic(
        code: "semantic.call.unsupported",
        message: "Function calls are deferred until dependency and termination semantics are available.",
        span: span
      )
      return nil
    }
  }

  /// A name has to already be bound in the enclosing lexical scope; the resolver never invents a
  /// binding, so an unknown name is a hard failure rather than a fresh type variable.
  private func resolveIdentifier(
    _ name: String,
    span: SourceSpan,
    expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TypedExpression? {
    guard let binding = context.bindings[name] else {
      sink.diagnostic(
        code: "semantic.name.unresolved",
        message: "Cannot resolve name '\(name)' in this lexical scope.",
        span: span
      )
      return nil
    }
    guard types.requireExpected(binding.type, expected: expected, span: span) else { return nil }
    return TypedExpression(kind: .identifier(name), type: binding.type, span: span)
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
}
