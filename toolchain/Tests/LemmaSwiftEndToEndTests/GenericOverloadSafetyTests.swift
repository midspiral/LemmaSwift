import Testing

@Test
func rejectsGenericHelpersThatCompeteWithConcreteSwiftOverloads() {
  let resolution = genericPipeline(
    """
    //@ pure
    //@ verify
    public func identity<Element>(_ value: Element) -> Element {
      return value
    }

    public func identity(_ value: Int) -> Int {
      return 0
    }

    //@ pure
    //@ verify
    public func useIdentity(_ value: Int) -> Int {
      return identity(value)
    }
    """
  ).resolution

  #expect(
    resolution.diagnostics.contains {
      $0.code == "semantic.callable.overload-unsupported"
    }
  )
}

@Test
func rejectsMonomorphicVerifiedFunctionsWithUnselectedOverloads() {
  let resolution = genericPipeline(
    """
    //@ pure
    //@ verify
    public func choose(_ value: Int) -> Int {
      return value
    }

    public func choose(_ value: Bool) -> Bool {
      return false
    }
    """
  ).resolution

  #expect(
    resolution.diagnostics.contains {
      $0.code == "semantic.callable.overload-unsupported"
    }
  )
}

@Test
func returnTypeOnlyOverloadsProduceADiagnosticInsteadOfCollidingInTheNamespace() {
  let resolution = genericPipeline(
    """
    //@ pure
    //@ verify
    public func value() -> Int {
      return 0
    }

    public func value() -> Bool {
      return false
    }
    """
  ).resolution

  #expect(resolution.module == nil)
  #expect(
    resolution.diagnostics.contains {
      $0.code == "semantic.callable.overload-unsupported"
    }
  )
}

@Test
func conditionalBranchesRemainOverloadBlockers() {
  let resolution = genericPipeline(
    """
    #if os(macOS)
    public func identity(_ value: Int) -> Int {
      return 0
    }
    #endif

    //@ pure
    //@ verify
    public func identity<Element>(_ value: Element) -> Element {
      return value
    }
    """
  ).resolution

  #expect(resolution.module == nil)
  #expect(
    resolution.diagnostics.contains {
      $0.code == "semantic.callable.overload-unsupported"
    }
  )
}
