import Testing

@Test
func genericParametersShadowQualifiedNominalTypesInSignatures() {
  let resolution = genericPipeline(
    sourceWithNestedNominal(
      genericFunction:
        """
        public func shadowedSignature<Element>(
          _ witness: Element, _ nested: Element.Nested
        ) -> Element {
          return witness
        }
        """
    )
  ).resolution

  #expect(Set(resolution.diagnostics.map(\.code)) == ["semantic.type.unsupported"])
}

@Test
func genericParametersShadowQualifiedNominalTypesInLocalAnnotations() {
  let resolution = genericPipeline(
    sourceWithNestedNominal(
      genericFunction:
        """
        public func shadowedLocal<Element>(_ witness: Element) -> Element {
          let ignored: Element.Nested = witness
          return witness
        }
        """
    )
  ).resolution

  #expect(
    Set(resolution.diagnostics.map(\.code))
      == ["semantic.compiler-binding.missing-variable-type"])
}

private func sourceWithNestedNominal(genericFunction: String) -> String {
  """
  public struct Element {
    public struct Nested {}
  }

  //@ pure
  //@ verify
  public func keepNested(_ value: Element.Nested) -> Element.Nested {
    return value
  }

  //@ pure
  //@ verify
  \(genericFunction)
  """
}
