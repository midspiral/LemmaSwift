// The type rules of the verification subset: which Swift type references have a semantic
// counterpart, whether two types agree, and what a bounded integer can hold.
// Every other resolver defers to this one, so the subset is defined in a single place.

struct SemanticTypeResolver {
  let sink: DiagnosticSink
  let nominals: NominalTable
  let bindings: CompilerBindingIndex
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
    from symbolID: String? = nil,
    span: SourceSpan? = nil
  ) -> SemanticType? {
    switch rawType.kind {
    case .named:
      return supportedNamedType(
        rawType, genericParameters: genericParameters, from: symbolID, span: span)
    case .optional:
      guard rawType.children.count == 1,
        let wrapped = resolveTypeIfSupported(
          rawType.children[0], genericParameters: genericParameters, from: symbolID, span: span),
        wrapped != .void
      else { return nil }
      return .optional(wrapped)
    case .array:
      guard rawType.children.count == 1,
        let element = resolveTypeIfSupported(
          rawType.children[0], genericParameters: genericParameters, from: symbolID, span: span),
        element != .void
      else { return nil }
      return .sequence(element)
    case .set:
      guard rawType.children.count == 1,
        let element = resolveTypeIfSupported(
          rawType.children[0], genericParameters: genericParameters, from: symbolID, span: span),
        isHashableModeled(element)
      else { return nil }
      return .set(element: element)
    case .dictionary:
      guard rawType.children.count == 2,
        let key = resolveTypeIfSupported(
          rawType.children[0], genericParameters: genericParameters, from: symbolID, span: span),
        isHashableModeled(key),
        let value = resolveTypeIfSupported(
          rawType.children[1], genericParameters: genericParameters, from: symbolID, span: span),
        value != .void
      else { return nil }
      return .dictionary(key: key, value: value)
    case .tuple, .function, .unsupported:
      return nil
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

  /// Named types the table does not list and shapes the subset has no counterpart for share
  /// one code, so "outside the subset" always reads the same way.
  func reportUnsupportedType(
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

extension SemanticTypeResolver {
  func resolveNamedType(
    _ rawType: RawTypeReference, span: SourceSpan, genericParameters: Set<String>,
    from symbolID: String?
  ) -> SemanticType? {
    guard
      let type = supportedNamedType(
        rawType, genericParameters: genericParameters, from: symbolID, span: span)
    else {
      if ["Character", "Swift.Character"].contains(rawType.spelling), !textProfile.admitsCharacter {
        sink.diagnostic(
          code: "semantic.character.outside-profile",
          message:
            "'Character' is one extended grapheme cluster, which the \(textProfile.rawValue) "
            + "text profile does not model; select the grapheme profile.",
          span: span)
        return nil
      }
      return reportUnsupportedType(rawType, span: span)
    }
    return type
  }

  func supportedNamedType(
    _ rawType: RawTypeReference, genericParameters: Set<String>, from symbolID: String?,
    span: SourceSpan?
  ) -> SemanticType? {
    let name = rawType.name ?? rawType.spelling
    if genericParameters.contains(name) { return .genericParameter(name) }
    if name.contains("."), let root = DottedName.root(of: name), genericParameters.contains(root) {
      return nil
    }
    if let symbolID, let span {
      if bindings.specifications.contains(span) {
        if let specification = bindings.specificationDeclaration(
          named: name, from: symbolID, typeOnly: true, at: span)
        {
          return nominals.type(of: specification.symbolID).map { .nominal(symbolID: $0.symbolID) }
        }
        guard !bindings.specificationHasTypeTarget(named: name, from: symbolID) else { return nil }
        return standardLibraryType(spelling: name)
      }
      switch bindings.lookup(at: span, purpose: .type, writtenName: name) {
      case .declaration(let declaration):
        return nominals.type(of: declaration.symbolID).map { .nominal(symbolID: $0.symbolID) }
      case .external(let reference): return standardLibraryType(usr: reference.usr)
      case .missing: break
      }
    }
    return name == "Void" || name == "()" ? .void : nil
  }

  private func standardLibraryType(usr: String) -> SemanticType? {
    switch usr {
    case "s:Sb": return .boolean
    case "s:Si": return .swiftInt
    case "s:s5UInt8V": return .swiftUInt8
    case "s:SS": return .string
    case "s:SJ": return textProfile.admitsCharacter ? .character : nil
    case "s:s4Voida": return .void
    default: return nil
    }
  }

  private func standardLibraryType(spelling: String) -> SemanticType? {
    switch spelling {
    case "Bool", "Swift.Bool": return .boolean
    case "Int", "Swift.Int": return .swiftInt
    case "UInt8", "Swift.UInt8": return .swiftUInt8
    case "String", "Swift.String": return .string
    case "Character", "Swift.Character": return textProfile.admitsCharacter ? .character : nil
    case "Void", "Swift.Void", "()": return .void
    default: return nil
    }
  }

  func resolveNominal(named name: String, from symbolID: String, span: SourceSpan) -> NominalType? {
    if let target = bindings.specificationDeclaration(
      named: name, from: symbolID, typeOnly: true, at: span)
    {
      return nominals.type(of: target.symbolID)
    }
    guard
      case .declaration(let target) = bindings.lookup(
        at: span, purpose: .type, writtenName: name)
    else { return nil }
    return nominals.type(of: target.symbolID)
  }
}
