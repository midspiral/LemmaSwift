// The literal forms of the expression grammar that need more than a single rule: integers, `nil`
// and array literals. They live together because each is meaningless on its own — every one takes
// its type from the context flowing down from the caller, which is why literals cannot be resolved
// bottom-up. Boolean literals stay inline in ExpressionResolver's switch: their rule is one guard.

extension ExpressionResolver {
  /// A literal is admitted when its decoded value lies in the module's text profile domain —
  /// ASCII without carriage return, or any scalar sequence. The decoding itself is the frontend's, via swift-syntax, so escapes,
  /// raw delimiters, and multiline forms arrive here as the value Swift's compiler would see.
  func resolveStringLiteral(
    _ value: String,
    span: SourceSpan,
    expected: SemanticType?
  ) -> TypedExpression? {
    guard textProfile.admitsLiteral(value) else {
      sink.diagnostic(
        code: "semantic.string.literal-outside-model",
        message:
          "String literal values must be ASCII without carriage return; non-ASCII scalars and "
          + "\\r are outside the \(textProfile.rawValue) text profile.",
        span: span
      )
      return nil
    }
    if expected == .character { return resolveCharacterLiteral(value, span: span) }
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
    // A set literal is Swift's array-literal conversion: `let s: Set<Int> = [1, 2]`. Duplicate
    // elements are harmless — Swift's Set keeps one, and so does Dafny's `{1, 1}` — so unlike a
    // dictionary literal nothing here needs distinctness.
    if let expected = types.optionalInjectionSourceType(for: expected),
      case .set(let expectedElement) = expected
    {
      guard
        let resolved = resolveSetLiteral(
          elements, expectedElement: expectedElement, span: span, context: &context)
      else { return nil }
      return resolved
    }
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

extension ExpressionResolver {
  fileprivate func resolveSetLiteral(
    _ elements: [ParsedExpression],
    expectedElement: SemanticType,
    span: SourceSpan,
    context: inout ExpressionContext
  ) -> TypedExpression? {
    var typedElements: [TypedExpression] = []
    for element in elements {
      guard
        let typedElement = resolveExpression(element, expected: expectedElement, context: &context),
        types.requireType(typedElement.type, equals: expectedElement, span: typedElement.span)
      else { return nil }
      typedElements.append(typedElement)
    }
    return TypedExpression(
      kind: .setLiteral(typedElements), type: .set(element: expectedElement), span: span)
  }

  /// A dictionary literal needs its type from context, and its keys must be literal scalars,
  /// pairwise distinct: Swift traps at runtime on a duplicated literal key, so a literal whose
  /// distinctness cannot be decided here would smuggle a trap past the prover.
  func resolveDictionaryLiteral(
    _ entries: [ParsedDictionaryEntry],
    span: SourceSpan,
    expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TypedExpression? {
    guard let expected = types.optionalInjectionSourceType(for: expected),
      case .dictionary(let keyType, let valueType) = expected
    else {
      sink.diagnostic(
        code: "semantic.dictionary.ambiguous",
        message: "A dictionary literal requires an explicit dictionary type context.",
        span: span
      )
      return nil
    }
    var typedEntries: [TypedDictionaryEntry] = []
    var seenKeys: [ParsedExpression] = []
    for entry in entries {
      guard literalKeySpelling(entry.key) != nil else {
        sink.diagnostic(
          code: "semantic.dictionary.non-literal-key",
          message:
            "Dictionary literal keys must be integer, string, or Bool literals, so their "
            + "distinctness is checkable; Swift traps on a duplicated key at runtime.",
          span: entry.key.span
        )
        return nil
      }
      if seenKeys.contains(where: { literalKeySpelling($0) == literalKeySpelling(entry.key) }) {
        sink.diagnostic(
          code: "semantic.dictionary.duplicate-key",
          message: "Dictionary literal keys must be distinct; Swift traps on a duplicate.",
          span: entry.key.span
        )
        return nil
      }
      seenKeys.append(entry.key)
      guard
        let typedKey = resolveExpression(entry.key, expected: keyType, context: &context),
        types.requireType(typedKey.type, equals: keyType, span: typedKey.span),
        let typedValue = resolveExpression(entry.value, expected: valueType, context: &context),
        types.requireType(typedValue.type, equals: valueType, span: typedValue.span)
      else { return nil }
      typedEntries.append(TypedDictionaryEntry(key: typedKey, value: typedValue))
    }
    return TypedExpression(
      kind: .dictionaryLiteral(typedEntries),
      type: .dictionary(key: keyType, value: valueType),
      span: span
    )
  }

  /// The canonical spelling of a literal key, or nil when the key is not a decidable literal.
  private func literalKeySpelling(_ expression: ParsedExpression) -> String? {
    switch expression {
    case .integer(let value, _): "i\(value)"
    case .string(let value, _): "s\(value)"
    case .boolean(let value, _): "b\(value)"
    default: nil
    }
  }
}
