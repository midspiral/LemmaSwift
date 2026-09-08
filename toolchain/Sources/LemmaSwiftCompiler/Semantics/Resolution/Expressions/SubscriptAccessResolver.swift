// Resolves the two admitted subscript models: partial array access and total dictionary lookup.

extension ExpressionResolver {
  func resolveSubscriptAccess(
    sequence: ParsedExpression,
    index: ParsedExpression,
    span: SourceSpan,
    expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TypedExpression? {
    guard let typedSequence = resolveExpression(sequence, expected: nil, context: &context) else {
      sink.diagnostic(
        code: "semantic.subscript.invalid",
        message: "Subscripts require a sequence or dictionary base.", span: span)
      return nil
    }
    if case .dictionary(let keyType, let valueType) = typedSequence.type {
      guard let typedKey = resolveExpression(index, expected: keyType, context: &context),
        types.requireType(typedKey.type, equals: keyType, span: typedKey.span),
        types.requireExpected(.optional(valueType), expected: expected, span: span)
      else { return nil }
      return TypedExpression(
        kind: .dictionaryLookup(dictionary: typedSequence, key: typedKey, default: nil),
        type: .optional(valueType), span: span)
    }
    guard case .sequence(let elementType) = typedSequence.type,
      let typedIndex = resolveExpression(index, expected: .swiftInt, context: &context),
      types.requireType(typedIndex.type, equals: .swiftInt, span: typedIndex.span),
      types.requireExpected(elementType, expected: expected, span: span)
    else {
      sink.diagnostic(
        code: "semantic.subscript.invalid",
        message: "Subscripts require a sequence and an Int index, or a dictionary and a key.",
        span: span)
      return nil
    }
    return TypedExpression(
      kind: .subscriptAccess(sequence: typedSequence, index: typedIndex),
      type: elementType, span: span)
  }
}
