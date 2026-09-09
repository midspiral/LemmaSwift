import Testing

@Test
func rejectsConstrainedAndLeakedGenericTypes() {
  let constrained = genericPipeline(
    """
    //@ verify
    public func constrained<Element: Equatable>(_ value: Element) -> Element {
      return value
    }
    """
  ).resolution
  #expect(
    constrained.diagnostics.contains { $0.code == "semantic.eligibility.generic-constraints" }
  )

  let leaked = genericPipeline(
    """
    //@ verify
    public func leaked(_ value: Element) -> Element {
      return value
    }
    """
  ).resolution
  #expect(leaked.diagnostics.contains { $0.code == "semantic.type.unsupported" })
}

@Test
func genericParametersShadowSameNamedNominalMetatypes() {
  let constructor = genericPipeline(
    """
    public struct Element {
      public let payload: Int
    }

    //@ pure
    //@ verify
    public func shadowedConstructor<Element>(
      _ witness: Element, _ value: Int
    ) -> Element {
      let fabricated = Element(payload: value)
      return witness
    }
    """
  ).resolution
  #expect(
    constructor.diagnostics.contains {
      $0.code == "semantic.compiler-binding.missing-variable-type"
    }
  )

  let staticCall = genericPipeline(
    """
    public struct Element {
      //@ pure
      //@ verify
      public static func moduleValue(_ value: Int) -> Int {
        return value
      }
    }

    //@ pure
    //@ verify
    public func shadowedStatic<Element>(_ witness: Element, _ value: Int) -> Int {
      return Element.moduleValue(value)
    }
    """
  ).resolution
  #expect(
    staticCall.diagnostics.contains {
      $0.code == "semantic.generics.metatype-unsupported"
    }
  )

  let enumConstructor = genericPipeline(
    """
    public enum Element<Payload> {
      case wrapped(Payload)
    }

    //@ pure
    //@ verify
    public func shadowedEnum<Element>(_ witness: Element) -> Element {
      let ignored = Element.wrapped(witness)
      return witness
    }
    """
  ).resolution
  #expect(
    enumConstructor.diagnostics.contains {
      $0.code == "semantic.compiler-binding.missing-variable-type"
    }
  )
  // The generic enum is otherwise unreachable. `Element.wrapped(...)` is rooted in the local
  // type parameter and must not pull the same-named module enum into semantic validation.
  #expect(!enumConstructor.diagnostics.contains { $0.code == "semantic.enum.generic" })
}

@Test
func refusesEqualityAndArithmeticOverUnconstrainedGenericValues() {
  let equality = genericPipeline(
    """
    //@ pure
    //@ verify
    public func same<Element>(_ left: Element, _ right: Element) -> Bool {
      return left == right
    }
    """
  ).resolution
  #expect(
    equality.diagnostics.contains { $0.code == "semantic.equality.unfaithful" }
  )

  let contractEquality = genericPipeline(
    """
    //@ pure
    //@ verify
    //@ ensures \\result == value
    public func identity<Element>(_ value: Element) -> Element {
      return value
    }
    """
  ).resolution
  #expect(
    contractEquality.diagnostics.contains { $0.code == "semantic.equality.unfaithful" }
  )

  let arithmetic = genericPipeline(
    """
    //@ pure
    //@ verify
    public func doubled<Element>(_ value: Element) -> Element {
      return value + value
    }
    """
  ).resolution
  #expect(arithmetic.diagnostics.contains { $0.code == "semantic.integer.required" })
}
