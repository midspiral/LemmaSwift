import Testing

@Test
func sameNamedGenericAndSequenceValueResolveAndVerifyInTheirSeparateNamespaces() throws {
  let pipeline = genericPipeline(
    """
    //@ pure
    //@ verify
    public func countShadow<Element>(_ seed: Element, _ Element: [Int]) -> Int {
      return Element.count
    }
    """
  )

  #expect(pipeline.resolution.succeeded)
  let dafny = try #require(pipeline.dafny)
  #expect(
    dafny.contains(
      "function countShadow<Element>(seed: Element, Element: seq<int>): int"
    )
  )
  let verification = try verifyGenericDafny(dafny)
  #expect(verification.succeeded, "\(verification.stdout)\n\(verification.stderr)")
}
