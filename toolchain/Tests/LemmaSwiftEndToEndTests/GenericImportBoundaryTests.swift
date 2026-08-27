// Imports are a negative boundary for generic verification until extraction carries compiler
// resolved identities for imported types, overloads, and extensions.

import Testing

@Test
func rejectsGenericDeclarationsInSourceBundlesWithExplicitImports() {
  let resolution = genericPipeline(
    """
    import Foundation

    //@ pure
    //@ verify
    public func identity<Element>(_ value: Element) -> Element { value }
    """
  ).resolution

  #expect(resolution.module == nil)
  #expect(
    Set(resolution.diagnostics.map(\.code)) == ["semantic.generics.imports-unsupported"]
  )
}
