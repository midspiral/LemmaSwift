// Container type rules and their Hashable boundary. Kept separate from name binding so changes
// to collection modeling do not obscure how a Swift type declaration is selected.

extension SemanticTypeResolver {
  func isHashableModeled(_ type: SemanticType) -> Bool { hashableIssue(type) == nil }

  func keyDescription(_ type: SemanticType) -> String {
    guard case .nominal(let symbolID) = type else { return type.displayName }
    return nominals.type(of: symbolID)?.qualifiedName ?? type.displayName
  }

  func hashableIssue(_ type: SemanticType) -> String? {
    switch type {
    case .boolean, .boundedInteger: return nil
    case .string:
      guard textProfile.stringEquality == .sequence else {
        return "hashes by canonical equivalence, which the \(textProfile.rawValue) text profile "
          + "does not model"
      }
      return nil
    case .optional(let wrapped), .sequence(let wrapped), .set(let wrapped):
      return hashableIssue(wrapped)
    case .dictionary(let key, let value): return hashableIssue(key) ?? hashableIssue(value)
    case .nominal(let symbolID): return nominalKeyIssue(symbolID)
    case .character: return "hashes by canonical equivalence, which the model cannot check"
    case .genericParameter(let name):
      return "is the type parameter '\(name)', which has no concrete Hashable evidence"
    case .void: return "has no values"
    }
  }

  private func requireHashableModeled(
    _ type: SemanticType, role: String, in rawType: RawTypeReference, span: SourceSpan
  ) -> Bool {
    guard let issue = hashableIssue(type) else { return true }
    sink.diagnostic(
      code: "semantic.type.unsupported-hashable",
      message:
        "'\(rawType.spelling)' needs a \(role) whose Hashable is structural — a standard-library "
        + "scalar, a container of such, or a local struct or enum with the synthesized "
        + "conformance; '\(keyDescription(type))' \(issue).",
      span: span
    )
    return false
  }

  func resolveSetType(
    _ rawType: RawTypeReference, span: SourceSpan, genericParameters: Set<String>,
    from symbolID: String?
  ) -> SemanticType? {
    guard rawType.children.count == 1,
      let element = resolveType(
        rawType.children[0], span: span, genericParameters: genericParameters, from: symbolID)
    else {
      sink.diagnostic(
        code: "semantic.type.invalid-set",
        message: "Set type '\(rawType.spelling)' must have one supported element type.", span: span)
      return nil
    }
    guard requireHashableModeled(element, role: "element", in: rawType, span: span) else {
      return nil
    }
    return .set(element: element)
  }

  func resolveDictionaryType(
    _ rawType: RawTypeReference, span: SourceSpan, genericParameters: Set<String>,
    from symbolID: String?
  ) -> SemanticType? {
    guard rawType.children.count == 2,
      let key = resolveType(
        rawType.children[0], span: span, genericParameters: genericParameters, from: symbolID),
      let value = resolveType(
        rawType.children[1], span: span, genericParameters: genericParameters, from: symbolID)
    else {
      sink.diagnostic(
        code: "semantic.type.invalid-dictionary",
        message: "Dictionary type '\(rawType.spelling)' must have supported key and value types.",
        span: span)
      return nil
    }
    guard requireHashableModeled(key, role: "key", in: rawType, span: span) else { return nil }
    guard value != .void else {
      sink.diagnostic(
        code: "semantic.type.dictionary-void", message: "Void cannot be a dictionary value type.",
        span: span)
      return nil
    }
    return .dictionary(key: key, value: value)
  }

  func resolveOptionalType(
    _ rawType: RawTypeReference, span: SourceSpan, genericParameters: Set<String>,
    from symbolID: String?
  ) -> SemanticType? {
    guard rawType.children.count == 1,
      let wrapped = resolveType(
        rawType.children[0], span: span, genericParameters: genericParameters, from: symbolID)
    else {
      sink.diagnostic(
        code: "semantic.type.invalid-optional",
        message: "Optional type '\(rawType.spelling)' must have one supported wrapped type.",
        span: span)
      return nil
    }
    guard wrapped != .void else {
      sink.diagnostic(
        code: "semantic.type.optional-void", message: "Void cannot be wrapped in an optional type.",
        span: span)
      return nil
    }
    return .optional(wrapped)
  }

  func resolveArrayType(
    _ rawType: RawTypeReference, span: SourceSpan, genericParameters: Set<String>,
    from symbolID: String?
  ) -> SemanticType? {
    guard rawType.children.count == 1,
      let element = resolveType(
        rawType.children[0], span: span, genericParameters: genericParameters, from: symbolID)
    else {
      sink.diagnostic(
        code: "semantic.type.invalid-array",
        message: "Array type '\(rawType.spelling)' must have one supported element type.",
        span: span)
      return nil
    }
    guard element != .void else {
      sink.diagnostic(
        code: "semantic.type.sequence-void", message: "Void cannot be an array element type.",
        span: span)
      return nil
    }
    return .sequence(element)
  }
}
