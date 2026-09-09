struct SemanticTypeResolver {
  let sink: DiagnosticSink
  let nominals: NominalTable
  let bindings: CompilerBindingIndex
  let textProfile: VerificationTextProfile
  let boundary: HashableBoundary
  let keyVisit = KeyVisit()

  func resolveTypeIfSupported(
    _ type: RawTypeReference, genericParameters: Set<String> = [],
    from symbolID: String? = nil, span: SourceSpan? = nil
  ) -> SemanticType? {
    resolveSupportedShape(type) {
      supportedNamedType($0, genericParameters: genericParameters, from: symbolID, span: span)
    }
  }

  func resolveType(
    _ type: RawTypeReference, span: SourceSpan, genericParameters: Set<String> = [],
    from symbolID: String? = nil
  ) -> SemanticType? {
    switch type.kind {
    case .named:
      return resolveNamedType(type, span, genericParameters, symbolID)
    case .optional:
      return resolveOptionalType(type, span: span, genericParameters: genericParameters, from: symbolID)
    case .array:
      return resolveArrayType(type, span: span, genericParameters: genericParameters, from: symbolID)
    case .set:
      return resolveSetType(type, span: span, genericParameters: genericParameters, from: symbolID)
    case .dictionary:
      return resolveDictionaryType(type, span: span, genericParameters: genericParameters, from: symbolID)
    case .tuple, .function, .unsupported: return unsupported(type, span)
    }
  }

  func unsupported(_ type: RawTypeReference, _ span: SourceSpan) -> SemanticType? {
    sink.reject(
      code: "semantic.type.unsupported",
      message: "Type '\(type.spelling)' is outside the scalar/sequence subset.", span: span)
  }

  private func resolveNamedType(
    _ type: RawTypeReference, _ span: SourceSpan, _ generics: Set<String>, _ symbolID: String?
  ) -> SemanticType? {
    if let value = supportedNamedType(
      type, genericParameters: generics, from: symbolID, span: span) { return value }
    if ["Character", "Swift.Character"].contains(type.spelling), !textProfile.admitsCharacter {
      return sink.reject(
        code: "semantic.character.outside-profile",
        message: "'Character' is one extended grapheme cluster, which the "
          + "\(textProfile.rawValue) text profile does not model; select the grapheme profile.",
        span: span)
    }
    return unsupported(type, span)
  }

  private func supportedNamedType(
    _ type: RawTypeReference, genericParameters: Set<String>, from symbolID: String?,
    span: SourceSpan?
  ) -> SemanticType? {
    let name = type.name ?? type.spelling
    if genericParameters.contains(name) { return .genericParameter(name) }
    if name.contains("."), let root = DottedName.root(of: name), genericParameters.contains(root) {
      return nil
    }
    if let symbolID, let span {
      if bindings.specifications.contains(span) {
        if let declaration = bindings.specificationDeclaration(
          named: name, from: symbolID, typeOnly: true, at: span)
        { return nominalType(declaration) }
        guard !bindings.specificationHasTypeTarget(named: name, from: symbolID) else { return nil }
        return standardType(spelling: name)
      }
      switch bindings.lookup(at: span, purpose: .type, writtenName: name) {
      case .declaration(let declaration): return nominalType(declaration)
      case .external(let reference): return standardType(usr: reference.usr)
      case .missing: return nil
      }
    }
    if let standard = standardType(spelling: name) { return standard }
    return bindings.declaration(canonicalTypeName: name).flatMap(nominalType)
  }

  private func nominalType(_ declaration: RawDeclaration) -> SemanticType? {
    nominals.type(of: declaration.symbolID).map { .nominal(symbolID: $0.symbolID) }
  }

  private func standardType(usr: String) -> SemanticType? {
    switch usr {
    case "s:Sb": .boolean
    case "s:Si": .swiftInt
    case "s:s5UInt8V": .swiftUInt8
    case "s:SS": .string
    case "s:SJ": textProfile.admitsCharacter ? .character : nil
    case "s:s4Voida": .void
    default: nil
    }
  }

  func standardType(spelling: String) -> SemanticType? {
    switch spelling {
    case "Bool", "Swift.Bool": .boolean
    case "Int", "Swift.Int": .swiftInt
    case "UInt8", "Swift.UInt8": .swiftUInt8
    case "String", "Swift.String": .string
    case "Character", "Swift.Character": textProfile.admitsCharacter ? .character : nil
    case "Void", "Swift.Void", "()": .void
    default: nil
    }
  }

  func resolveNominal(named name: String, from symbolID: String, span: SourceSpan) -> NominalType? {
    if let target = bindings.specificationDeclaration(
      named: name, from: symbolID, typeOnly: true, at: span)
    { return nominals.type(of: target.symbolID) }
    guard case .declaration(let target) = bindings.lookup(
      at: span, purpose: .type, writtenName: name) else { return nil }
    return nominals.type(of: target.symbolID)
  }
}
