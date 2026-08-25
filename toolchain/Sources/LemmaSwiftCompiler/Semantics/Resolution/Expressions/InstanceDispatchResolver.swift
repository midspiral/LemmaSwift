// Instance dispatch is a narrow probe over lexical nominal values. A failed probe is silent so
// ordinary qualified-name lookup can report the real error; a matched receiver becomes `self`.

extension ExpressionResolver {
  /// `receiver.member(...)` where the receiver is a value of a verified struct. Nil — with no
  /// diagnostic — when this is not that shape; a genuine failure inside the call is reported and
  /// returns a resolved-but-nil result.
  func resolveInstanceCall(
    receiver: ParsedExpression,
    member: String,
    arguments: [ParsedArgument],
    span: SourceSpan,
    expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TypedExpression?? {
    var probe = context
    guard let typedReceiver = expressionIfNominal(receiver, context: &probe),
      case .nominal(let symbolID) = typedReceiver.type,
      let owner = nominals.qualifiedName(of: symbolID),
      case .found(let callable) = callables.lookupExact("\(owner).\(member)")
    else { return nil }

    context = probe
    return applyCallable(
      callable,
      receiver: typedReceiver,
      arguments: arguments,
      span: span,
      expected: expected,
      context: &context
    )
  }

  /// Resolves only the identifier shape that can be an admitted immutable receiver. Failing here
  /// means this was not an instance call, so no diagnostic is emitted by the probe.
  private func expressionIfNominal(
    _ expression: ParsedExpression,
    context: inout ExpressionContext
  ) -> TypedExpression? {
    guard case .identifier(let name, _) = expression,
      let binding = context.bindings[name],
      case .nominal = binding.type
    else { return nil }
    return TypedExpression(kind: .identifier(name), type: binding.type, span: expression.span)
  }
}
