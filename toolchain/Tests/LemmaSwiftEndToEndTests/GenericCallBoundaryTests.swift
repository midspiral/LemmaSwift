// Generic declarations are verified parametrically. SourceKit supplies concrete call-site
// substitutions for Swift bodies; specification comments have no compiler expression to query.

import Testing

@Test
func usesCompilerSubstitutionsForGenericBodyCalls() throws {
  let bodyPipeline = genericPipeline(
    """
    //@ pure
    //@ verify
    public func identity<Element>(_ value: Element) -> Element { value }

    //@ pure
    //@ verify
    public func useIdentity(_ value: Int) -> Int { identity(value) }
    """
  )
  #expect(bodyPipeline.resolution.module != nil)
  #expect(!bodyPipeline.resolution.diagnostics.contains { $0.severity == .error })
  let bodyDafny = try #require(bodyPipeline.dafny)
  let verification = try verifyGenericDafny(bodyDafny)
  #expect(verification.succeeded, "\(verification.stdout)\n\(verification.stderr)")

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
  #expect(recursiveCall.module != nil)
  #expect(!recursiveCall.diagnostics.contains { $0.severity == .error })

  let forwardedCall = genericPipeline(
    """
    //@ pure
    //@ verify
    public func identity<Element>(_ value: Element) -> Element { value }

    //@ pure
    //@ verify
    public func forward<Input>(_ value: Input) -> Input { identity(value) }
    """
  ).resolution
  #expect(forwardedCall.module != nil)
  #expect(!forwardedCall.diagnostics.contains { $0.severity == .error })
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
  #expect(moduleQualified.module != nil)
  #expect(!moduleQualified.diagnostics.contains { $0.severity == .error })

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
