// SwiftParser cannot expand declaration macros, so Raw may miss generated overloads or the body
// that Swift actually gives a selected generic declaration.

import Testing

@Test
func rejectsAnAttributedGenericBeforeItsBodyCanBeVerified() {
  let pipeline = genericPipeline(
    """
    //@ pure
    //@ verify
    @GenerateBody
    public func identity<Element>(_ value: Element) -> Element {
      return value
    }
    """
  )

  #expect(pipeline.resolution.module == nil)
  #expect(
    Set(pipeline.resolution.diagnostics.map(\.code))
      == ["semantic.generics.macro-expansion-uncertain"]
  )
}

@Test
func rejectsGenericVerificationWhenFreestandingMacrosCouldAddOverloads() {
  let pipeline = genericPipeline(
    """
    #generateDeclarations()

    //@ pure
    //@ verify
    public func identity<Element>(_ value: Element) -> Element {
      return value
    }
    """
  )

  #expect(pipeline.resolution.module == nil)
  #expect(
    Set(pipeline.resolution.diagnostics.map(\.code))
      == ["semantic.generics.macro-expansion-uncertain"]
  )
}
