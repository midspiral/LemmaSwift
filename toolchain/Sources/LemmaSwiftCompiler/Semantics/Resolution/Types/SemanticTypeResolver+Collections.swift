extension SemanticTypeResolver {
  func isHashableModeled(_ type: SemanticType) -> Bool { hashableIssue(type) == nil }

  func keyDescription(_ type: SemanticType) -> String {
    guard case .nominal(let id) = type else { return type.displayName }
    return nominals.type(of: id)?.qualifiedName ?? type.displayName
  }

  func hashableIssue(_ type: SemanticType) -> String? {
    switch type {
    case .boolean, .boundedInteger: nil
    case .string:
      textProfile.stringEquality == .sequence ? nil
        : "hashes by canonical equivalence, which the \(textProfile.rawValue) text profile "
          + "does not model"
    case .optional(let value), .sequence(let value), .set(let value): hashableIssue(value)
    case .dictionary(let key, let value): hashableIssue(key) ?? hashableIssue(value)
    case .nominal(let id): nominalKeyIssue(id)
    case .character: "hashes by canonical equivalence, which the model cannot check"
    case .genericParameter(let name):
      "is the type parameter '\(name)', which has no concrete Hashable evidence"
    case .void: "has no values"
    }
  }

  private func requireHashable(
    _ type: SemanticType, role: String, raw: RawTypeReference, span: SourceSpan
  ) -> Bool {
    guard let issue = hashableIssue(type) else { return true }
    return sink.fail(
      code: "semantic.type.unsupported-hashable",
      message: "'\(raw.spelling)' needs a \(role) whose Hashable is structural — a standard-library "
        + "scalar, a container of such, or a local struct or enum with the synthesized "
        + "conformance; '\(keyDescription(type))' \(issue).", span: span)
  }

  func resolveSetType(
    _ raw: RawTypeReference, span: SourceSpan, genericParameters: Set<String>, from id: String?
  ) -> SemanticType? {
    guard let element = singleChild(raw, span, genericParameters, id) else {
      return sink.reject(
        code: "semantic.type.invalid-set",
        message: "Set type '\(raw.spelling)' must have one supported element type.", span: span)
    }
    guard requireHashable(element, role: "element", raw: raw, span: span) else { return nil }
    return .set(element: element)
  }

  func resolveDictionaryType(
    _ raw: RawTypeReference, span: SourceSpan, genericParameters: Set<String>, from id: String?
  ) -> SemanticType? {
    guard raw.children.count == 2,
      let key = resolveType(
        raw.children[0], span: span, genericParameters: genericParameters, from: id),
      let value = resolveType(
        raw.children[1], span: span, genericParameters: genericParameters, from: id)
    else {
      return sink.reject(
        code: "semantic.type.invalid-dictionary",
        message: "Dictionary type '\(raw.spelling)' must have supported key and value types.",
        span: span)
    }
    guard requireHashable(key, role: "key", raw: raw, span: span) else { return nil }
    guard value != .void else {
      return sink.reject(
        code: "semantic.type.dictionary-void",
        message: "Void cannot be a dictionary value type.", span: span)
    }
    return .dictionary(key: key, value: value)
  }

  func resolveOptionalType(
    _ raw: RawTypeReference, span: SourceSpan, genericParameters: Set<String>, from id: String?
  ) -> SemanticType? {
    guard let value = singleChild(raw, span, genericParameters, id) else {
      return sink.reject(
        code: "semantic.type.invalid-optional",
        message: "Optional type '\(raw.spelling)' must have one supported wrapped type.", span: span)
    }
    guard value != .void else {
      return sink.reject(
        code: "semantic.type.optional-void",
        message: "Void cannot be wrapped in an optional type.", span: span)
    }
    return .optional(value)
  }

  func resolveArrayType(
    _ raw: RawTypeReference, span: SourceSpan, genericParameters: Set<String>, from id: String?
  ) -> SemanticType? {
    guard let value = singleChild(raw, span, genericParameters, id) else {
      return sink.reject(
        code: "semantic.type.invalid-array",
        message: "Array type '\(raw.spelling)' must have one supported element type.", span: span)
    }
    guard value != .void else {
      return sink.reject(
        code: "semantic.type.sequence-void",
        message: "Void cannot be an array element type.", span: span)
    }
    return .sequence(value)
  }

  private func singleChild(
    _ raw: RawTypeReference, _ span: SourceSpan, _ generics: Set<String>, _ id: String?
  ) -> SemanticType? {
    guard raw.children.count == 1 else { return nil }
    return resolveType(raw.children[0], span: span, genericParameters: generics, from: id)
  }
}
