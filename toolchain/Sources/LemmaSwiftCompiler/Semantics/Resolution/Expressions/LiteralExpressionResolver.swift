extension ExpressionResolver {
  func resolveStringLiteral(
    _ value: String, span: SourceSpan, expected: SemanticType?
  ) -> TypedExpression? {
    guard admitLiteral(value, span: span) else { return nil }
    if expected == .character { return resolveCharacterLiteral(value, span: span) }
    guard types.requireExpected(.string, expected: expected, span: span) else { return nil }
    return TypedExpression(kind: .stringLiteral(value), type: .string, span: span)
  }

  func resolveIntegerLiteral(
    _ value: Int64, span: SourceSpan, expected: SemanticType?
  ) -> TypedExpression? {
    let contextual = types.optionalInjectionSourceType(for: expected)
    let type = contextual?.isInteger == true ? contextual! : .swiftInt
    let representable = types.integerIsRepresentable(value, in: type)
    guard type.isInteger, types.requireExpected(type, expected: expected, span: span), representable
    else {
      if !representable {
        sink.diagnostic(
          code: "semantic.integer.out-of-range",
          message: "Integer literal \(value) is outside \(type.displayName).", span: span)
      }
      return nil
    }
    return TypedExpression(kind: .integerLiteral(value), type: type, span: span)
  }

  func resolveNilLiteral(span: SourceSpan, expected: SemanticType?) -> TypedExpression? {
    guard let expected, case .optional = expected else {
      return sink.reject(
        code: "semantic.nil.ambiguous",
        message: "'nil' requires an explicit optional type context.", span: span)
    }
    return TypedExpression(kind: .nilLiteral, type: expected, span: span)
  }

  func resolveSequenceLiteral(
    _ elements: [ParsedExpression], span: SourceSpan, expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TypedExpression? {
    if let expected = types.optionalInjectionSourceType(for: expected),
      case .set(let element) = expected
    {
      return resolveSetLiteral(elements, element: element, span: span, context: &context)
    }
    let expectedElement: SemanticType? = {
      guard let expected = types.optionalInjectionSourceType(for: expected),
        case .sequence(let element) = expected else { return nil }
      return element
    }()
    guard !elements.isEmpty || expectedElement != nil else {
      return sink.reject(
        code: "semantic.sequence.empty-ambiguous",
        message: "An empty array literal requires an explicit sequence type context.", span: span)
    }
    guard let resolved = resolveElements(elements, expected: expectedElement, context: &context)
    else { return nil }
    let type = SemanticType.sequence(resolved.type)
    guard types.requireExpected(type, expected: expected, span: span) else { return nil }
    return TypedExpression(kind: .sequenceLiteral(resolved.values), type: type, span: span)
  }

  private func resolveElements(
    _ expressions: [ParsedExpression], expected: SemanticType?,
    context: inout ExpressionContext
  ) -> (values: [TypedExpression], type: SemanticType)? {
    var values: [TypedExpression] = []
    var elementType = expected
    for expression in expressions {
      guard let value = resolveExpression(expression, expected: elementType, context: &context)
      else { return nil }
      elementType = elementType ?? value.type
      guard types.requireType(value.type, equals: elementType!, span: value.span) else { return nil }
      values.append(value)
    }
    return elementType.map { (values, $0) }
  }

  private func resolveSetLiteral(
    _ elements: [ParsedExpression], element: SemanticType, span: SourceSpan,
    context: inout ExpressionContext
  ) -> TypedExpression? {
    guard let resolved = resolveElements(elements, expected: element, context: &context) else {
      return nil
    }
    return TypedExpression(
      kind: .setLiteral(resolved.values), type: .set(element: element), span: span)
  }

  func resolveDictionaryLiteral(
    _ entries: [ParsedDictionaryEntry], span: SourceSpan, expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TypedExpression? {
    guard let expected = types.optionalInjectionSourceType(for: expected),
      case .dictionary(let keyType, let valueType) = expected
    else {
      return sink.reject(
        code: "semantic.dictionary.ambiguous",
        message: "A dictionary literal requires an explicit dictionary type context.", span: span)
    }
    var values: [TypedDictionaryEntry] = []
    var keys: Set<String> = []
    for entry in entries {
      guard let keySpelling = literalKeySpelling(entry.key) else {
        return sink.reject(
          code: "semantic.dictionary.non-literal-key",
          message: "Dictionary literal keys must be integer, string, or Bool literals, so their "
            + "distinctness is checkable; Swift traps on a duplicated key at runtime.",
          span: entry.key.span)
      }
      guard keys.insert(keySpelling).inserted else {
        return sink.reject(
          code: "semantic.dictionary.duplicate-key",
          message: "Dictionary literal keys must be distinct; Swift traps on a duplicate.",
          span: entry.key.span)
      }
      guard let key = resolveExpression(entry.key, expected: keyType, context: &context),
        let value = resolveExpression(entry.value, expected: valueType, context: &context),
        types.requireType(key.type, equals: keyType, span: key.span),
        types.requireType(value.type, equals: valueType, span: value.span)
      else { return nil }
      values.append(TypedDictionaryEntry(key: key, value: value))
    }
    return TypedExpression(kind: .dictionaryLiteral(values), type: expected, span: span)
  }

  private func literalKeySpelling(_ expression: ParsedExpression) -> String? {
    switch expression {
    case .integer(let value, _): "i\(value)"
    case .string(let value, _): "s\(value)"
    case .boolean(let value, _): "b\(value)"
    default: nil
    }
  }
}
