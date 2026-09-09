// Resolves bare expressions and the subset's one mutating collection statement.

extension StatementResolver {
  func resolveBareExpression(
    _ expression: ParsedExpression,
    context: inout ExpressionContext
  ) -> TypedStatement? {
    if case .call(let callee, let arguments, let span) = expression,
      case .member(let receiver, "append", _) = callee
    {
      return resolveSequenceAppend(
        receiver: receiver, arguments: arguments, span: span, context: &context)
    }
    // `insert`/`remove` are set mutations only when the receiver is a local set binding;
    // any other receiver falls through to expression resolution, so a user type may still
    // declare methods with these names.
    if case .call(let callee, let arguments, let span) = expression,
      case .member(let receiver, let member, _) = callee,
      member == "insert" || member == "remove",
      case .identifier(let name, _) = receiver,
      case .set = context.bindings[name]?.type
    {
      return resolveSetMutation(
        operation: member, receiver: receiver, arguments: arguments, span: span,
        context: &context)
    }
    guard
      let typedExpression = expressions.resolveExpression(
        expression,
        expected: nil,
        context: &context
      )
    else { return nil }
    return .expression(typedExpression)
  }

  /// Swift permits `append` only through a mutable binding. Supporting a property path would also
  /// require modelling writeback to its owner, so the receiver is deliberately a plain local.
  private func resolveSequenceAppend(
    receiver: ParsedExpression,
    arguments: [ParsedArgument],
    span: SourceSpan,
    context: inout ExpressionContext
  ) -> TypedStatement? {
    guard case .identifier(let name, _) = receiver else {
      return sink.reject(
        "semantic.sequence-append.unsupported-receiver",
        "'append' is supported only on a mutable local array.", at: span
      )
    }
    guard let binding = context.bindings[name] else {
      return sink.reject(
        "semantic.sequence-append.unknown-name", "Cannot append to unknown name '\(name)'.",
        at: span)
    }
    guard binding.isMutable else {
      return sink.reject(
        "semantic.sequence-append.immutable", "Cannot append to immutable binding '\(name)'.",
        at: span)
    }
    guard case .sequence(let elementType) = binding.type else {
      return sink.reject(
        "semantic.sequence-append.non-sequence",
        "'append' requires an array, but '\(name)' has type \(binding.type.displayName).", at: span
      )
    }
    guard arguments.count == 1 else {
      return sink.reject(
        "semantic.sequence-append.arity",
        "'append' takes exactly one argument, not \(arguments.count).", at: span)
    }
    let argument = arguments[0]
    guard argument.label == nil else {
      return sink.reject(
        "semantic.sequence-append.argument-label", "'append' takes an unlabeled argument.",
        at: argument.value.span)
    }
    guard
      let value = expressions.resolveExpression(
        argument.value,
        expected: elementType,
        context: &context
      ),
      types.requireType(value.type, equals: elementType, span: value.span)
    else { return nil }
    return .sequenceAppend(name: name, value: value, span: span)
  }
}
