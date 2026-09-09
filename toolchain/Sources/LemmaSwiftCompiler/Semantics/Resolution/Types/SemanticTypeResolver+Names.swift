// Translates a compiler-selected Swift type declaration into the verification type model.
// Specification comments use their isolated resolver because SourceKit does not parse comments.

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
    // Omitted return clauses are synthetic and have no token for SourceKit to bind.
    if name == "Void" || name == "()" { return .void }
    return nil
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
