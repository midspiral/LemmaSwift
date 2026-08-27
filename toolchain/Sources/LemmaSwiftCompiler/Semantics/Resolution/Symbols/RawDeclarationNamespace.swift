// The complete Swift declaration namespace, including declarations that verification does not
// admit. Resolution consults it before proof-only symbol tables so pruning cannot change which
// lexical declaration a source spelling names.

struct RawDeclarationNamespace: Sendable {
  private let declaredQualifiedNames: Set<String>
  private let declaredTypeQualifiedNames: Set<String>
  private let lexicalScopesBySymbolID: [String: [String]]

  init(in bundle: RawExtractionBundle) {
    let declarations = bundle.files.flatMap(\.declarations)
    // Every declaration is a blocker. Properties and enum cases can hold callable values; types,
    // aliases, and initializers are call-shaped; unsupported declarations still win Swift lookup.
    declaredQualifiedNames = Set(declarations.map(\.qualifiedName))
    declaredTypeQualifiedNames = Set(
      declarations.compactMap { Self.introducesTypeName($0) ? $0.qualifiedName : nil }
    )
    let declarationsBySymbolID = Dictionary(
      declarations.map { ($0.symbolID, $0) },
      uniquingKeysWith: { first, _ in first }
    )
    lexicalScopesBySymbolID = Dictionary(
      declarations.map {
        (
          $0.symbolID,
          Self.lexicalScopes(for: $0, declarationsBySymbolID: declarationsBySymbolID)
        )
      },
      uniquingKeysWith: { first, _ in first }
    )
  }

  /// Swift searches actual declaration parents, then file scope. A dotted lookup also stops when
  /// its first component resolves in a scope: failure to find a later member cannot fall through
  /// and reinterpret the root as an unrelated declaration in an outer scope.
  func lexicalTarget(for reference: String, from symbolID: String) -> String? {
    lexicalTarget(for: reference, from: symbolID, among: declaredQualifiedNames)
  }

  /// Type position has a separate Swift namespace: a function named `Int` does not shadow the
  /// standard-library type, while a local struct or type alias does.
  func lexicalTypeTarget(for reference: String, from symbolID: String) -> String? {
    lexicalTarget(for: reference, from: symbolID, among: declaredTypeQualifiedNames)
  }

  private func lexicalTarget(
    for reference: String,
    from symbolID: String,
    among declarations: Set<String>
  ) -> String? {
    let root = reference.split(separator: ".").first.map(String.init) ?? reference
    for scope in lexicalScopesBySymbolID[symbolID] ?? [""] {
      let target = Self.qualify(reference, in: scope)
      if declarations.contains(target) { return target }
      if reference.contains("."), declarations.contains(Self.qualify(root, in: scope)) {
        return target
      }
    }
    return nil
  }

  /// Declarations with callable signatures compete for Swift overload selection even when the
  /// verification subset models only one of their declaration kinds.
  static func isCallableOverloadParticipant(_ declaration: RawDeclaration) -> Bool {
    switch declaration.kind {
    case .freeFunction, .staticMethod, .instanceMethod, .initializer, .computedProperty,
      .storedProperty, .enumCase, .protocolRequirement, .structure, .enumeration, .class, .actor,
      .typeAlias:
      return true
    case .protocol, .extension: return false
    }
  }

  private static func introducesTypeName(_ declaration: RawDeclaration) -> Bool {
    switch declaration.kind {
    case .structure, .enumeration, .protocol, .class, .actor, .typeAlias:
      return true
    case .extension, .freeFunction, .staticMethod, .instanceMethod, .initializer,
      .computedProperty, .storedProperty, .enumCase, .protocolRequirement:
      return false
    }
  }

  private static func qualify(_ name: String, in scope: String) -> String {
    scope.isEmpty ? name : "\(scope).\(name)"
  }

  private static func lexicalScopes(
    for declaration: RawDeclaration,
    declarationsBySymbolID: [String: RawDeclaration]
  ) -> [String] {
    var scopes: [String] = []
    var parentSymbolID = declaration.parentSymbolID
    var visited: Set<String> = []
    while let symbolID = parentSymbolID, visited.insert(symbolID).inserted,
      let parent = declarationsBySymbolID[symbolID]
    {
      scopes.append(parent.qualifiedName)
      parentSymbolID = parent.parentSymbolID
    }
    scopes.append("")
    return scopes
  }
}
