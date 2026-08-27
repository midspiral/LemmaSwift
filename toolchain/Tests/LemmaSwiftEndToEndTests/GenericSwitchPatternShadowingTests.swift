import Testing

@Test
func genericParametersShadowMultiComponentEnumPatternQualifiers() {
  let resolution = genericPipeline(
    """
    public enum Mode {
      case idle
    }

    public struct Element {
      public enum Nested {
        case idle
      }
    }

    //@ pure
    //@ verify
    public func keepNestedElement(_ value: Element.Nested) -> Element.Nested {
      return value
    }

    //@ pure
    //@ verify
    public func score<Element>(_ witness: Element, _ mode: Mode) -> Int {
      switch mode {
      case Element.Nested.idle:
        return 0
      default:
        return 1
      }
    }
    """
  ).resolution

  #expect(Set(resolution.diagnostics.map(\.code)) == ["semantic.generics.metatype-unsupported"])
}
