// The literal forms of the expression grammar that need more than a single rule: integers, `nil`
// and array literals. They live together because each is meaningless on its own — every one takes
// its type from the context flowing down from the caller, which is why literals cannot be resolved
// bottom-up. Boolean literals stay inline in ExpressionResolver's switch: their rule is one guard.

extension ExpressionResolver {
  /// A literal is admitted when its decoded value lies in the text domain: ASCII without
  /// carriage return. The decoding itself is the frontend's, via swift-syntax, so escapes,
  /// raw delimiters, and multiline forms arrive here as the value Swift's compiler would see.
  func resolveStringLiteral(
    _ value: String,
    span: SourceSpan,
    expected: SemanticType?
  ) -> TypedExpression? {
    guard ASCII.isTextDomainValue(value) else {
      sink.diagnostic(
        code: "semantic.string.literal-outside-model",
        message:
          "String literal values must be ASCII without carriage return; non-ASCII scalars and "
          + "\\r are outside the asciiNoCR text profile.",
        span: span
      )
      return nil
    }
    guard types.requireExpected(.string, expected: expected, span: span) else { return nil }
    return TypedExpression(kind: .stringLiteral(value), type: .string, span: span)
  }

  /// An integer literal adopts the contextual value type whenever it is an integer, including
  /// beneath optional layers, and falls back to `Int` otherwise. Optional promotion itself is
  /// added by the outer expression resolver.
  func resolveIntegerLiteral(
    _ value: Int64,
    span: SourceSpan,
    expected: SemanticType?
  ) -> TypedExpression? {
    let contextualType = types.optionalInjectionSourceType(for: expected)
    let type = contextualType?.isInteger == true ? contextualType! : .swiftInt
    guard type.isInteger, types.requireExpected(type, expected: expected, span: span),
      types.integerIsRepresentable(value, in: type)
    else {
      // Re-tested here on purpose: a literal that is both mistyped and out of range
      // reports the range as well as the mismatch.
      if !types.integerIsRepresentable(value, in: type) {
        sink.diagnostic(
          code: "semantic.integer.out-of-range",
          message: "Integer literal \(value) is outside \(type.displayName).",
          span: span
        )
      }
      return nil
    }
    return TypedExpression(kind: .integerLiteral(value), type: type, span: span)
  }

  /// `nil` carries no type of its own, so it is legal only where an optional type is already
  /// expected. Anywhere else there is nothing to infer from and the literal is ambiguous.
  func resolveNilLiteral(span: SourceSpan, expected: SemanticType?) -> TypedExpression? {
    guard let expected, case .optional = expected else {
      sink.diagnostic(
        code: "semantic.nil.ambiguous",
        message: "'nil' requires an explicit optional type context.",
        span: span
      )
      return nil
    }
    return TypedExpression(kind: .nilLiteral, type: expected, span: span)
  }

  /// An array literal takes its element type from the expected type when the caller supplied one,
  /// and otherwise from its first element. An empty literal has neither and so needs a context.
  func resolveSequenceLiteral(
    _ elements: [ParsedExpression],
    span: SourceSpan,
    expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TypedExpression? {
    let expectedElement = expectedElementType(of: expected)
    if elements.isEmpty, expectedElement == nil {
      sink.diagnostic(
        code: "semantic.sequence.empty-ambiguous",
        message: "An empty array literal requires an explicit sequence type context.",
        span: span
      )
      return nil
    }
    guard
      let resolved = resolveSequenceElements(
        elements,
        expectedElement: expectedElement,
        context: &context
      )
    else { return nil }
    let type = SemanticType.sequence(resolved.elementType)
    guard types.requireExpected(type, expected: expected, span: span) else { return nil }
    return TypedExpression(kind: .sequenceLiteral(resolved.elements), type: type, span: span)
  }

  private func expectedElementType(of expected: SemanticType?) -> SemanticType? {
    guard let expected = types.optionalInjectionSourceType(for: expected),
      case .sequence(let element) = expected
    else { return nil }
    return element
  }

  /// Unlike parameter resolution, this loop bails on the first bad element: the element
  /// type is inferred from what came before, so continuing would compound the error.
  private func resolveSequenceElements(
    _ elements: [ParsedExpression],
    expectedElement: SemanticType?,
    context: inout ExpressionContext
  ) -> TypedSequenceElements? {
    var typedElements: [TypedExpression] = []
    var elementType = expectedElement
    for element in elements {
      guard
        let typedElement = resolveExpression(
          element,
          expected: elementType,
          context: &context
        )
      else { return nil }
      if elementType == nil { elementType = typedElement.type }
      guard let elementType,
        types.requireType(typedElement.type, equals: elementType, span: typedElement.span)
      else { return nil }
      typedElements.append(typedElement)
    }
    guard let elementType else { return nil }
    return TypedSequenceElements(elements: typedElements, elementType: elementType)
  }
}

/// The elements of an array literal together with the single type they all agreed on.
private struct TypedSequenceElements {
  let elements: [TypedExpression]
  let elementType: SemanticType
}
