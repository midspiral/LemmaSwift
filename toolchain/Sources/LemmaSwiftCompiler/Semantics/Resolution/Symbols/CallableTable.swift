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
  private var bySymbolID: [String: Callable] = [:]

  func register(_ callables: [Callable]) {
    for callable in callables { bySymbolID[callable.symbolID] = callable }
  }

  func lookup(_ symbolID: String) -> CallableLookup {
    bySymbolID[symbolID].map(CallableLookup.found) ?? .unavailable(symbolID)
  }
}

enum CallableLookup {
  case found(Callable)
  case unavailable(String)
}
