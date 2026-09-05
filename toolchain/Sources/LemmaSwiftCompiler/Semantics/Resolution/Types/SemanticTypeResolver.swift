// The type rules of the verification subset: which Swift type references have a semantic
// counterpart, whether two types agree, and what a bounded integer can hold.
// Every other resolver defers to this one, so the subset is defined in a single place.

struct SemanticTypeResolver {
  let sink: DiagnosticSink
  let nominals: NominalTable
  let namespace: RawDeclarationNamespace
  /// Whether `String` keys hash the way Dafny compares them is a profile question — Swift
  /// hashes by canonical equivalence, which only an ASCII domain makes scalar equality.
  let textProfile: VerificationTextProfile
  /// What the key rule for local structs and enums reads, and the recursion guard it shares.
  let boundary: HashableBoundary
  let keyVisit = KeyVisit()

  /// The same type interpretation as `resolveType`, without diagnostics. Analyses of unselected
  /// declarations use this to ask whether a type is demonstrably the same as a selected type;
  /// an unsupported spelling is simply not evidence and therefore fails closed.
  func resolveTypeIfSupported(
    _ rawType: RawTypeReference,
    genericParameters: Set<String> = [],
    from symbolID: String? = nil
  ) -> SemanticType? {
    switch rawType.kind {
    case .named:
      return supportedNamedType(
        rawType, genericParameters: genericParameters, from: symbolID)
    case .optional:
      guard rawType.children.count == 1,
        let wrapped = resolveTypeIfSupported(
          rawType.children[0], genericParameters: genericParameters, from: symbolID),
        wrapped != .void
      else { return nil }
      return .optional(wrapped)
    case .array:
      guard rawType.children.count == 1,
        let element = resolveTypeIfSupported(
          rawType.children[0], genericParameters: genericParameters, from: symbolID),
        element != .void
      else { return nil }
      return .sequence(element)
    case .set:
      guard rawType.children.count == 1,
        let element = resolveTypeIfSupported(
          rawType.children[0], genericParameters: genericParameters, from: symbolID),
        isHashableModeled(element)
      else { return nil }
      return .set(element: element)
    case .dictionary:
      guard rawType.children.count == 2,
        let key = resolveTypeIfSupported(
          rawType.children[0], genericParameters: genericParameters, from: symbolID),
        isHashableModeled(key),
        let value = resolveTypeIfSupported(
          rawType.children[1], genericParameters: genericParameters, from: symbolID),
        value != .void
      else { return nil }
      return .dictionary(key: key, value: value)
    case .tuple, .function, .unsupported:
      return nil
    }
  }

  /// The element/key types a Dafny `set`/`map` can faithfully carry. Swift keys collections on
  /// `Hashable`, so admitting a type is asserting that its hashing agrees with structural
  /// equality: true of standard-library scalars and of the standard-library containers of keys,
  /// whose synthesised conformances cannot be redefined, and of a local struct or enum exactly
  /// when the declaration boundary shows its conformance is the synthesized one.
  func isHashableModeled(_ type: SemanticType) -> Bool { hashableIssue(type) == nil }

  /// A type as a refusal names it: a local type by its Swift name, not its symbol ID.
  func keyDescription(_ type: SemanticType) -> String {
    guard case .nominal(let symbolID) = type else { return type.displayName }
    return nominals.type(of: symbolID)?.qualifiedName ?? type.displayName
  }

  /// Why a type is not a key, or nil when it is one. `String` hashes by canonical equivalence,
  /// so it qualifies only under a profile where that is sequence equality.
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

  func resolveType(
    _ rawType: RawTypeReference,
    span: SourceSpan,
    genericParameters: Set<String> = [],
    from symbolID: String? = nil
  ) -> SemanticType? {
    switch rawType.kind {
    case .named:
      return resolveNamedType(
        rawType, span: span, genericParameters: genericParameters, from: symbolID)
    case .optional:
      return resolveOptionalType(
        rawType, span: span, genericParameters: genericParameters, from: symbolID)
    case .array:
      return resolveArrayType(
        rawType, span: span, genericParameters: genericParameters, from: symbolID)
    case .set:
      return resolveSetType(
        rawType, span: span, genericParameters: genericParameters, from: symbolID)
    case .dictionary:
      return resolveDictionaryType(
        rawType, span: span, genericParameters: genericParameters, from: symbolID)
    case .tuple, .function, .unsupported:
      return reportUnsupportedType(rawType, span: span)
    }
  }

  /// Set elements and dictionary keys must be hashable-modeled scalars — see
  /// `isHashableModeled` — so both resolvers share this reporting guard.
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

  private func resolveSetType(
    _ rawType: RawTypeReference,
    span: SourceSpan,
    genericParameters: Set<String>,
    from symbolID: String?
  ) -> SemanticType? {
    guard rawType.children.count == 1,
      let element = resolveType(
        rawType.children[0], span: span, genericParameters: genericParameters, from: symbolID)
    else {
      sink.diagnostic(
        code: "semantic.type.invalid-set",
        message: "Set type '\(rawType.spelling)' must have one supported element type.",
        span: span
      )
      return nil
    }
    guard requireHashableModeled(element, role: "element", in: rawType, span: span) else {
      return nil
    }
    return .set(element: element)
  }

  private func resolveDictionaryType(
    _ rawType: RawTypeReference,
    span: SourceSpan,
    genericParameters: Set<String>,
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
        message:
          "Dictionary type '\(rawType.spelling)' must have supported key and value types.",
        span: span
      )
      return nil
    }
    guard requireHashableModeled(key, role: "key", in: rawType, span: span) else { return nil }
    guard value != .void else {
      sink.diagnostic(
        code: "semantic.type.dictionary-void",
        message: "Void cannot be a dictionary value type.",
        span: span
      )
      return nil
    }
    return .dictionary(key: key, value: value)
  }

  /// The closed table of scalar types the subset admits, spelled both bare and
  /// module-qualified because the extractor preserves whichever the source wrote.
  private func resolveNamedType(
    _ rawType: RawTypeReference,
    span: SourceSpan,
    genericParameters: Set<String>,
    from symbolID: String?
  ) -> SemanticType? {
    guard
      let type = supportedNamedType(
        rawType, genericParameters: genericParameters, from: symbolID)
    else {
      if ["Character", "Swift.Character"].contains(rawType.spelling), !textProfile.admitsCharacter {
        sink.diagnostic(
          code: "semantic.character.outside-profile",
          message:
            "'Character' is one extended grapheme cluster, which the \(textProfile.rawValue) "
            + "text profile does not model; select the grapheme profile.",
          span: span
        )
        return nil
      }
      return reportUnsupportedType(rawType, span: span)
    }
    return type
  }

  private func supportedNamedType(
    _ rawType: RawTypeReference,
    genericParameters: Set<String>,
    from symbolID: String?
  ) -> SemanticType? {
    let name = rawType.name ?? rawType.spelling
    if genericParameters.contains(name) { return .genericParameter(name) }
    // `Element.Nested` is a dependent member type when `Element` is scoped generic syntax. It
    // must not fall through to an unrelated module nominal that happens to have the same name.
    if name.contains("."),
      let root = DottedName.root(of: name),
      genericParameters.contains(root)
    {
      return nil
    }
    // A lexical type root wins even when the source spells `Swift.Int`: `Swift` may itself name a
    // local nominal rather than the standard-library module. Unsupported aliases fail closed here.
    if let symbolID,
      let target = namespace.lexicalTypeTarget(for: name, from: symbolID)
    {
      guard let nominal = nominals.lookupExact(target) else { return nil }
      return .nominal(symbolID: nominal.symbolID)
    }
    switch name {
    case "Bool", "Swift.Bool": return .boolean
    case "Int", "Swift.Int": return .swiftInt
    case "UInt8", "Swift.UInt8": return .swiftUInt8
    case "Void", "Swift.Void", "()": return .void
    case "String", "Swift.String": return .string
    case "Character", "Swift.Character": return textProfile.admitsCharacter ? .character : nil
    default: return nil
    }
  }

  func resolveNominal(named name: String, from symbolID: String) -> NominalType? {
    guard let target = namespace.lexicalTypeTarget(for: name, from: symbolID) else { return nil }
    return nominals.lookupExact(target)
  }

  /// An unsupported wrapped type reports twice on purpose: once for the inner type from the
  /// recursive call, then once for the optional that cannot be formed around it.
  private func resolveOptionalType(
    _ rawType: RawTypeReference,
    span: SourceSpan,
    genericParameters: Set<String>,
    from symbolID: String?
  ) -> SemanticType? {
    guard rawType.children.count == 1,
      let wrapped = resolveType(
        rawType.children[0], span: span, genericParameters: genericParameters, from: symbolID)
    else {
      sink.diagnostic(
        code: "semantic.type.invalid-optional",
        message: "Optional type '\(rawType.spelling)' must have one supported wrapped type.",
        span: span
      )
      return nil
    }
    guard wrapped != .void else {
      sink.diagnostic(
        code: "semantic.type.optional-void",
        message: "Void cannot be wrapped in an optional type.",
        span: span
      )
      return nil
    }
    return .optional(wrapped)
  }

  /// As with optionals, an unsupported element reports both the inner failure and this one.
  private func resolveArrayType(
    _ rawType: RawTypeReference,
    span: SourceSpan,
    genericParameters: Set<String>,
    from symbolID: String?
  ) -> SemanticType? {
    guard rawType.children.count == 1,
      let element = resolveType(
        rawType.children[0], span: span, genericParameters: genericParameters, from: symbolID)
    else {
      sink.diagnostic(
        code: "semantic.type.invalid-array",
        message: "Array type '\(rawType.spelling)' must have one supported element type.",
        span: span
      )
      return nil
    }
    guard element != .void else {
      sink.diagnostic(
        code: "semantic.type.sequence-void",
        message: "Void cannot be an array element type.",
        span: span
      )
      return nil
    }
    return .sequence(element)
  }

  /// Named types the table does not list and shapes the subset has no counterpart for share
  /// one code, so "outside the subset" always reads the same way.
  private func reportUnsupportedType(
    _ rawType: RawTypeReference,
    span: SourceSpan
  ) -> SemanticType? {
    sink.diagnostic(
      code: "semantic.type.unsupported",
      message: "Type '\(rawType.spelling)' is outside the scalar/sequence subset.",
      span: span
    )
    return nil
  }
}
