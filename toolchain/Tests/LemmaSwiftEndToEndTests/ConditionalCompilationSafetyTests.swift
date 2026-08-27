import Testing

@Test
func conditionalStoredPropertiesCannotBeMergedIntoOneDatatypeShape() {
  let resolution = genericPipeline(
    """
    public struct State {
      #if os(macOS)
      public let macValue: Int
      #else
      public let otherValue: Int
      #endif
    }

    //@ pure
    //@ verify
    public func zero(_ state: State) -> Int {
      return 0
    }
    """
  ).resolution

  #expect(resolution.module == nil)
  #expect(resolution.diagnostics.contains { $0.code == "semantic.conditional-compilation" })
}

@Test
func selectedConditionalDeclarationFailsClosed() {
  let resolution = genericPipeline(
    """
    #if os(macOS)
    //@ pure
    //@ verify
    public func value() -> Int {
      return 0
    }
    #endif
    """
  ).resolution

  #expect(resolution.module == nil)
  #expect(
    resolution.diagnostics.contains {
      $0.code == "semantic.eligibility.conditional-compilation"
    }
  )
}
