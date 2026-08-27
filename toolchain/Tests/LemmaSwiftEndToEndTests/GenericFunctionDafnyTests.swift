// Generic free functions cross the whole product pipeline: Swift syntax, scoped semantic type
// parameters, backend-neutral IR, and native Dafny polymorphism.

import Testing

@Test
func emitsAndVerifiesStandaloneParametricFunctions() throws {
  let pipeline = genericPipeline(
    """
    //@ pure
    //@ verify
    public func passthrough<Element>(_ value: Element) -> Element {
      return value
    }

    //@ pure
    //@ verify
    public func singleton<Element>(_ value: Element) -> [Element] {
      return [value]
    }

    """
  )

  #expect(pipeline.resolution.succeeded)
  let dafny = try #require(pipeline.dafny)
  #expect(dafny.contains("function passthrough<Element>(value: Element): Element"))
  #expect(dafny.contains("function singleton<Element>(value: Element): seq<Element>"))

  let verification = try verifyGenericDafny(dafny)
  #expect(verification.succeeded, "\(verification.stdout)\n\(verification.stderr)")
  #expect(verification.stdout.contains("0 errors"))
}
