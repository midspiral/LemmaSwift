// The collection mutation statements: `Set.insert`/`Set.remove` and dictionary subscript
// assignment. All three follow `append`'s discipline — a mutable plain local receiver, value
// semantics, statement position only — so a mutating operation can never be mistaken for a
// pure call, and no property-path writeback has to be modeled.

extension StatementResolver {
  /// `name[index] = value`. A dictionary is the only admitted base: Swift defines assigning
  /// nil there as key removal, which is carried as a nil typed value. An array base is refused
  /// — element assignment needs its own bounds story — naming what would be required.
  func resolveSubscriptAssignment(
    name: String,
    index: ParsedExpression,
    value: ParsedExpression,
    span: SourceSpan,
    context: inout ExpressionContext
  ) -> TypedStatement? {
    guard let binding = requireMutableLocal(name, operation: "indexed assignment", span: span,
      context: &context)
    else { return nil }
    guard case .dictionary(let keyType, let valueType) = binding.type else {
      sink.diagnostic(
        code: "semantic.subscript-assignment.unsupported-base",
        message:
          "Indexed assignment is supported only on a mutable local dictionary; "
          + "'\(name)' has type \(binding.type.displayName).",
        span: span
      )
      return nil
    }
    guard
      let typedIndex = expressions.resolveExpression(index, expected: keyType, context: &context),
      types.requireType(typedIndex.type, equals: keyType, span: typedIndex.span)
    else { return nil }
    if case .nilLiteral = value {
      return .dictionaryAssignment(name: name, key: typedIndex, value: nil, span: span)
    }
    guard
      let typedValue = expressions.resolveExpression(
        value, expected: valueType, context: &context),
      types.requireType(typedValue.type, equals: valueType, span: typedValue.span)
    else { return nil }
    return .dictionaryAssignment(name: name, key: typedIndex, value: typedValue, span: span)
  }

  /// `name.insert(x)` / `name.remove(x)` on a mutable local set. The discarded Swift results
  /// (`(inserted, memberAfterInsert)` and the removed element) are not modeled; using either
  /// value keeps the call an expression, which the expression resolver refuses on its own.
  func resolveSetMutation(
    operation: String,
    receiver: ParsedExpression,
    arguments: [ParsedArgument],
    span: SourceSpan,
    context: inout ExpressionContext
  ) -> TypedStatement? {
    guard case .identifier(let name, _) = receiver else {
      sink.diagnostic(
        code: "semantic.set-mutation.unsupported-receiver",
        message: "'\(operation)' is supported only on a mutable local set.",
        span: span
      )
      return nil
    }
    guard let binding = requireMutableLocal(name, operation: "'\(operation)'", span: span,
      context: &context)
    else { return nil }
    guard case .set(let elementType) = binding.type else {
      sink.diagnostic(
        code: "semantic.set-mutation.non-set",
        message:
          "'\(operation)' requires a set, but '\(name)' has type \(binding.type.displayName).",
        span: span
      )
      return nil
    }
    guard arguments.count == 1, let argument = arguments.first, argument.label == nil else {
      sink.diagnostic(
        code: "semantic.set-mutation.arity",
        message: "'\(operation)' takes exactly one unlabeled argument.",
        span: span
      )
      return nil
    }
    guard
      let value = expressions.resolveExpression(
        argument.value, expected: elementType, context: &context),
      types.requireType(value.type, equals: elementType, span: value.span)
    else { return nil }
    return operation == "insert"
      ? .setInsert(name: name, value: value, span: span)
      : .setRemove(name: name, value: value, span: span)
  }

  private func requireMutableLocal(
    _ name: String,
    operation: String,
    span: SourceSpan,
    context: inout ExpressionContext
  ) -> LocalBinding? {
    guard let binding = context.bindings[name] else {
      sink.diagnostic(
        code: "semantic.collection-mutation.unknown-name",
        message: "Cannot apply \(operation) to unknown name '\(name)'.",
        span: span
      )
      return nil
    }
    guard binding.isMutable else {
      sink.diagnostic(
        code: "semantic.collection-mutation.immutable",
        message: "Cannot apply \(operation) to immutable binding '\(name)'.",
        span: span
      )
      return nil
    }
    return binding
  }
}
