// Interprets canonical SourceKit type spellings. Name lookup has already happened in Swift;
// this adapter only maps compiler-selected Swift types into the verification type model.

extension SemanticTypeResolver {
  func resolveCompilerType(
    _ rawType: RawTypeReference,
    genericParameters: Set<String>
  ) -> SemanticType? {
    switch rawType.kind {
    case .named:
      let name = rawType.name ?? rawType.spelling
      if genericParameters.contains(name) { return .genericParameter(name) }
      if let standard = standardCompilerType(name) { return standard }
      guard let declaration = bindings.declaration(canonicalTypeName: name),
        let nominal = nominals.type(of: declaration.symbolID)
      else { return nil }
      return .nominal(symbolID: nominal.symbolID)
    case .optional:
      return compilerUnary(rawType, genericParameters: genericParameters).flatMap {
        $0 == .void ? nil : .optional($0)
      }
    case .array:
      return compilerUnary(rawType, genericParameters: genericParameters).flatMap {
        $0 == .void ? nil : .sequence($0)
      }
    case .set:
      return compilerUnary(rawType, genericParameters: genericParameters).flatMap {
        isHashableModeled($0) ? .set(element: $0) : nil
      }
    case .dictionary:
      guard rawType.children.count == 2,
        let key = resolveCompilerType(rawType.children[0], genericParameters: genericParameters),
        isHashableModeled(key),
        let value = resolveCompilerType(rawType.children[1], genericParameters: genericParameters),
        value != .void
      else { return nil }
      return .dictionary(key: key, value: value)
    case .tuple, .function, .unsupported:
      return nil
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

  private func compilerUnary(
    _ rawType: RawTypeReference,
    genericParameters: Set<String>
  ) -> SemanticType? {
    guard rawType.children.count == 1 else { return nil }
    return resolveCompilerType(rawType.children[0], genericParameters: genericParameters)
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
}
