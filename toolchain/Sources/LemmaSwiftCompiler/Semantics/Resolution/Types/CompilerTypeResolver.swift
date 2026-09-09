extension SemanticTypeResolver {
  func resolveCompilerType(
    _ type: RawTypeReference, genericParameters: Set<String>
  ) -> SemanticType? {
    resolveTypeIfSupported(type, genericParameters: genericParameters)
  }

  func resolveCompilerCallable(
    _ type: RawTypeReference, genericParameters: Set<String>
  ) -> (parameters: [SemanticType], result: SemanticType)? {
    guard type.kind == .function, !type.children.isEmpty else { return nil }
    let resolved = type.children.compactMap {
      resolveCompilerType($0, genericParameters: genericParameters)
    }
    guard resolved.count == type.children.count, let result = resolved.last else { return nil }
    return (Array(resolved.dropLast()), result)
  }

  func resolveSupportedShape(
    _ type: RawTypeReference, named: (RawTypeReference) -> SemanticType?
  ) -> SemanticType? {
    func child(_ index: Int) -> SemanticType? {
      guard type.children.indices.contains(index) else { return nil }
      return resolveSupportedShape(type.children[index], named: named)
    }
    switch type.kind {
    case .named: return named(type)
    case .optional:
      guard type.children.count == 1, let value = child(0), value != .void else { return nil }
      return .optional(value)
    case .array:
      guard type.children.count == 1, let value = child(0), value != .void else { return nil }
      return .sequence(value)
    case .set:
      guard type.children.count == 1, let value = child(0), isHashableModeled(value) else {
        return nil
      }
      return .set(element: value)
    case .dictionary:
      guard type.children.count == 2, let key = child(0), isHashableModeled(key),
        let value = child(1), value != .void else { return nil }
      return .dictionary(key: key, value: value)
    case .tuple, .function, .unsupported: return nil
    }
  }
}
