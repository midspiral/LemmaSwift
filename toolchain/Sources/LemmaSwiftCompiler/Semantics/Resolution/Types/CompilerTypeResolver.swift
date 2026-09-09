// Interprets canonical SourceKit type spellings. Name lookup has already happened in Swift;
// this adapter only maps compiler-selected Swift types into the verification type model.

extension SemanticTypeResolver {
  func resolveCompilerType(
    _ rawType: RawTypeReference,
    genericParameters: Set<String>
  ) -> SemanticType? {
    resolveSupportedShape(rawType) { type in
      let name = type.name ?? type.spelling
      if genericParameters.contains(name) { return .genericParameter(name) }
      if let standard = standardCompilerType(name) { return standard }
      guard let declaration = bindings.declaration(canonicalTypeName: name),
        let nominal = nominals.type(of: declaration.symbolID)
      else { return nil }
      return .nominal(symbolID: nominal.symbolID)
    }
  }

  func resolveCompilerCallable(
    _ rawType: RawTypeReference,
    genericParameters: Set<String>
  ) -> (parameters: [SemanticType], result: SemanticType)? {
    guard rawType.kind == .function, !rawType.children.isEmpty else { return nil }
    let resolved = rawType.children.compactMap {
      resolveCompilerType($0, genericParameters: genericParameters)
    }
    guard resolved.count == rawType.children.count, let result = resolved.last else { return nil }
    return (Array(resolved.dropLast()), result)
  }

  private func standardCompilerType(_ name: String) -> SemanticType? {
    switch name {
    case "Swift.Bool", "Bool": .boolean
    case "Swift.Int", "Int": .swiftInt
    case "Swift.UInt8", "UInt8": .swiftUInt8
    case "Swift.String", "String": .string
    case "Swift.Character", "Character": textProfile.admitsCharacter ? .character : nil
    case "Swift.Void", "Void", "()": .void
    default: nil
    }
  }

  func resolveSupportedShape(
    _ rawType: RawTypeReference,
    named: (RawTypeReference) -> SemanticType?
  ) -> SemanticType? {
    switch rawType.kind {
    case .named:
      return named(rawType)
    case .optional:
      guard rawType.children.count == 1,
        let wrapped = resolveSupportedShape(rawType.children[0], named: named),
        wrapped != .void
      else { return nil }
      return .optional(wrapped)
    case .array:
      guard rawType.children.count == 1,
        let element = resolveSupportedShape(rawType.children[0], named: named),
        element != .void
      else { return nil }
      return .sequence(element)
    case .set:
      guard rawType.children.count == 1,
        let element = resolveSupportedShape(rawType.children[0], named: named),
        isHashableModeled(element)
      else { return nil }
      return .set(element: element)
    case .dictionary:
      guard rawType.children.count == 2,
        let key = resolveSupportedShape(rawType.children[0], named: named),
        isHashableModeled(key),
        let value = resolveSupportedShape(rawType.children[1], named: named),
        value != .void
      else { return nil }
      return .dictionary(key: key, value: value)
    case .tuple, .function, .unsupported:
      return nil
    }
  }
}
