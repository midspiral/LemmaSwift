// What a call site is allowed to name. Populated once every selected function has a signature,
// then read while resolving bodies and contracts — the same shared-reference arrangement as the
// diagnostic sink, because the collaborators are built before the signatures exist.

typealias Callable = ResolvedFunctionSignature

extension ResolvedFunctionSignature {
  var symbolID: String { declaration.symbolID }
  var qualifiedName: String { declaration.qualifiedName }
  var declarationKind: RawDeclarationKind { declaration.kind }
  var classification: TypedCallClassification { declaration.selection == .external ? .trustedExternal : .verifiedPure }
  var hasReceiver: Bool { parameters.first?.localName == "self" }
}

final class CallableTable: @unchecked Sendable {
  private var bySymbolID: [String: Callable] = [:]

  func register(_ callables: [Callable]) { for callable in callables { bySymbolID[callable.symbolID] = callable } }

  func lookup(_ symbolID: String) -> Callable? { bySymbolID[symbolID] }
}
