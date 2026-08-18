// What a call site is allowed to name. Populated once every selected function has a signature,
// then read while resolving bodies and contracts — the same shared-reference arrangement as the
// diagnostic sink, because the collaborators are built before the signatures exist.

/// One callable a body or contract may refer to.
struct Callable: Sendable {
  let symbolID: String
  let qualifiedName: String
  let parameters: [TypedParameter]
  let returnType: SemanticType
}

final class CallableTable: @unchecked Sendable {
  private var byQualifiedName: [String: Callable] = [:]

  func register(_ callables: [Callable]) {
    for callable in callables { byQualifiedName[callable.qualifiedName] = callable }
  }

  /// Accepts the fully qualified spelling, and also a bare name when exactly one callable ends
  /// with it — so a sibling function can be called unqualified from inside the same type without
  /// the resolver having to model lexical scope. Ambiguity is refused rather than guessed.
  func lookup(_ name: String) -> CallableLookup {
    if let exact = byQualifiedName[name] { return .found(exact) }
    let suffix = "." + name
    let matches = byQualifiedName.values.filter { $0.qualifiedName.hasSuffix(suffix) }
      .sorted { $0.qualifiedName < $1.qualifiedName }
    switch matches.count {
    case 0: return .unknown
    case 1: return .found(matches[0])
    default: return .ambiguous(matches.map(\.qualifiedName))
    }
  }
}

enum CallableLookup {
  case found(Callable)
  case unknown
  case ambiguous([String])
}
