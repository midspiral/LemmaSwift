// What a call site is allowed to name. Populated once every selected function has a signature,
// then read while resolving bodies and contracts — the same shared-reference arrangement as the
// diagnostic sink, because the collaborators are built before the signatures exist.

/// One callable a body or contract may refer to.
struct Callable: Sendable {
  let symbolID: String
  let qualifiedName: String
  /// Keeps property access distinct from method application. Both are callable after lowering,
  /// but Swift does not permit their source spellings to be interchanged.
  let declarationKind: RawDeclarationKind
  let genericParameters: [String]
  let parameters: [TypedParameter]
  let returnType: SemanticType
  let classification: TypedCallClassification

  var hasReceiver: Bool {
    parameters.first?.localName == "self"
  }
}

final class CallableTable: @unchecked Sendable {
  private let namespace: RawDeclarationNamespace
  private var byQualifiedName: [String: Callable] = [:]

  init(namespace: RawDeclarationNamespace) {
    self.namespace = namespace
  }

  func register(_ callables: [Callable]) {
    for callable in callables { byQualifiedName[callable.qualifiedName] = callable }
  }

  func lexicalTarget(for reference: String, from symbolID: String) -> String? {
    namespace.lexicalTarget(for: reference, from: symbolID)
  }

  func lookupResolved(_ qualifiedName: String) -> CallableLookup {
    byQualifiedName[qualifiedName].map(CallableLookup.found)
      ?? .unavailable(qualifiedName)
  }

  /// Receiver typing has already established the complete owner, so instance dispatch and
  /// computed-property access must never perform another lexical search.
  func lookupExact(_ qualifiedName: String) -> CallableLookup {
    byQualifiedName[qualifiedName].map(CallableLookup.found) ?? .unknown
  }
}

enum CallableLookup {
  case found(Callable)
  case unavailable(String)
  case unknown
}
