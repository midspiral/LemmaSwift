// Generic declarations are verified parametrically, but source calls stay fail-closed until the
// frontend can carry Swift compiler-resolved declaration identities.

import Testing

@Test
func rejectsSourceCallsToGenericVerifiedFunctions() {
  let bodyCall = genericPipeline(
    """
    //@ pure
    //@ verify
    public func identity<Element>(_ value: Element) -> Element { value }

    //@ pure
    //@ verify
    public func useIdentity(_ value: Int) -> Int { identity(value) }
    """
  ).resolution
  #expect(
    Set(bodyCall.diagnostics.map(\.code)) == ["semantic.generics.call-unsupported"]
  )

  let contractCall = genericPipeline(
    """
    //@ pure
    //@ verify
    public func identity<Element>(_ value: Element) -> Element { value }

    //@ pure
    //@ verify
    //@ ensures identity(value) == value
    public func useIdentity(_ value: Int) -> Int { value }
    """
  ).resolution
  #expect(
    Set(contractCall.diagnostics.map(\.code)) == ["semantic.generics.call-unsupported"]
  )

  let recursiveCall = genericPipeline(
    """
    //@ pure
    //@ verify
    public func recurse<Element>(_ value: Element) -> Element { recurse(value) }
    """
  ).resolution
  #expect(
    Set(recursiveCall.diagnostics.map(\.code)) == ["semantic.generics.call-unsupported"]
  )
}

@Test
func moduleLikeRootsNeverCanonicalizeToGenericFreeFunctions() {
  let moduleQualified = genericPipeline(
    """
    //@ pure
    //@ verify
    public func identity<Element>(_ value: Element) -> Element { value }

    //@ pure
    //@ verify
    public func useIdentity(_ value: Int) -> Int { Core.identity(value) }
    """,
    moduleName: "Core"
  ).resolution
  #expect(Set(moduleQualified.diagnostics.map(\.code)) == ["semantic.generics.call-unsupported"])

  // With `-module-name Optional`, Swift resolves this spelling to its implicit Optional enum case,
  // not to the local free function. Raw must never reinterpret the root as a module qualifier.
  expectUnknownGenericCall(
    """
    //@ pure
    //@ verify
    public func some<Element>(_ value: Element) -> Element? {
      let result: Element? = nil
      return result
    }

    //@ pure
    //@ verify
    public func useSome(_ value: Int) -> Int? { Optional.some(value) }
    """,
    moduleName: "Optional"
  )

  // `MemoryLayout.size(ofValue:)` is another implicit-standard-library static member that wins
  // over a same-spelled free function when the configured module has that name.
  expectUnknownGenericCall(
    """
    //@ pure
    //@ verify
    public func size<Element>(ofValue value: Element) -> Int { 0 }

    //@ pure
    //@ verify
    public func useSize(_ value: Int) -> Int { MemoryLayout.size(ofValue: value) }
    """,
    moduleName: "MemoryLayout"
  )
}

private func expectUnknownGenericCall(_ source: String, moduleName: String) {
  let resolution = genericPipeline(source, moduleName: moduleName).resolution
  #expect(resolution.module == nil)
  #expect(Set(resolution.diagnostics.map(\.code)) == ["semantic.call.unknown"])
}
