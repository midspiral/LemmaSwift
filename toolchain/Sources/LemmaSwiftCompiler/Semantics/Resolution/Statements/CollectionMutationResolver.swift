extension StatementResolver {
  func resolveSubscriptAssignment(
    name: String, index: ParsedExpression, value: ParsedExpression, span: SourceSpan,
    context: inout ExpressionContext
  ) -> TypedStatement? {
    guard let binding = mutableLocal(
      name, operation: "indexed assignment", span: span, context: context) else { return nil }
    switch binding.type {
    case .sequence(let element):
      guard let index = expressions.resolveExpression(index, expected: .swiftInt, context: &context),
        let value = expressions.resolveExpression(value, expected: element, context: &context),
        types.requireType(index.type, equals: .swiftInt, span: index.span),
        types.requireType(value.type, equals: element, span: value.span) else { return nil }
      return .sequenceAssignment(name: name, index: index, value: value, span: span)
    case .dictionary(let keyType, let valueType):
      guard let key = expressions.resolveExpression(index, expected: keyType, context: &context),
        types.requireType(key.type, equals: keyType, span: key.span) else { return nil }
      if case .nilLiteral = value {
        return .dictionaryAssignment(name: name, key: key, value: nil, span: span)
      }
      guard let value = expressions.resolveExpression(
        value, expected: valueType, context: &context),
        types.requireType(value.type, equals: valueType, span: value.span) else { return nil }
      return .dictionaryAssignment(name: name, key: key, value: value, span: span)
    default:
      return sink.reject(
        code: "semantic.subscript-assignment.unsupported-base",
        message: "Indexed assignment is supported only on a mutable local array or dictionary; "
          + "'\(name)' has type \(binding.type.displayName).", span: span)
    }
  }

  func resolveSetMutation(
    operation: String, receiver: ParsedExpression, arguments: [ParsedArgument], span: SourceSpan,
    context: inout ExpressionContext
  ) -> TypedStatement? {
    guard case .identifier(let name, _) = receiver else {
      return sink.reject(
        code: "semantic.set-mutation.unsupported-receiver",
        message: "'\(operation)' is supported only on a mutable local set.", span: span)
    }
    guard let binding = mutableLocal(
      name, operation: "'\(operation)'", span: span, context: context) else { return nil }
    guard case .set(let element) = binding.type else {
      return sink.reject(
        code: "semantic.set-mutation.non-set",
        message: "'\(operation)' requires a set, but '\(name)' has type "
          + "\(binding.type.displayName).", span: span)
    }
    guard arguments.count == 1, arguments[0].label == nil else {
      return sink.reject(
        code: "semantic.set-mutation.arity",
        message: "'\(operation)' takes exactly one unlabeled argument.", span: span)
    }
    guard let value = expressions.resolveExpression(
      arguments[0].value, expected: element, context: &context),
      types.requireType(value.type, equals: element, span: value.span) else { return nil }
    return operation == "insert" ? .setInsert(name: name, value: value, span: span)
      : .setRemove(name: name, value: value, span: span)
  }

  private func mutableLocal(
    _ name: String, operation: String, span: SourceSpan, context: ExpressionContext
  ) -> LocalBinding? {
    guard let binding = context.bindings[name] else {
      return sink.reject(
        code: "semantic.collection-mutation.unknown-name",
        message: "Cannot apply \(operation) to unknown name '\(name)'.", span: span)
    }
    guard binding.isMutable else {
      return sink.reject(
        code: "semantic.collection-mutation.immutable",
        message: "Cannot apply \(operation) to immutable binding '\(name)'.", span: span)
    }
    return binding
  }
}
