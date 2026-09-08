import Testing

@Test
func rejectsGenericExternsAndGenericMethodsAtTheirDeclarationBoundaries() {
  let genericExtern = genericPipeline(
    """
    public protocol GenericService {
      //@ extern
      static func load<Element>(_ value: Element) -> Element
    }

    //@ pure
    //@ verify
    //@ ensures GenericService.load(value) == value
    public func useService(_ value: Int) -> Int {
      return value
    }
    """
  ).resolution
  #expect(
    genericExtern.diagnostics.contains {
      $0.code == "semantic.generics.trusted-unsupported"
    }
  )
  #expect(
    genericExtern.diagnostics.contains {
      $0.code == "semantic.generics.unsupported-declaration"
    }
  )

  for method in [
    """
    public struct Host {
      public let marker: Int

      //@ pure
      //@ verify
      public func identity<Element>(_ value: Element) -> Element {
        return value
      }
    }
    """,
    """
    public struct Host {
      public let marker: Int

      //@ pure
      //@ verify
      public static func identity<Element>(_ value: Element) -> Element {
        return value
      }
    }
    """,
  ] {
    let resolution = genericPipeline(method).resolution
    #expect(
      resolution.diagnostics.contains {
        $0.code == "semantic.generics.unsupported-declaration"
      }
    )
  }
}

@Test
func rejectsReturnOnlyGenericParametersAndEveryConstraintSpelling() {
  let returnOnly = genericPipeline(
    """
    //@ pure
    //@ verify
    public func make<Element>(_ seed: Int) -> Element {
      return seed
    }
    """
  ).resolution
  #expect(
    returnOnly.diagnostics.contains { $0.code == "semantic.generics.not-inferred" }
  )

  let constrainedSources = [
    """
    //@ pure
    //@ verify
    public func inline<Element: Equatable>(_ value: Element) -> Element {
      return value
    }
    """,
    """
    //@ pure
    //@ verify
    public func trailing<Element>(_ value: Element) -> Element where Element: Equatable {
      return value
    }
    """,
    """
    //@ pure
    //@ verify
    public func packed<each Element>(_ values: repeat each Element) -> Int {
      return 0
    }
    """,
  ]
  for source in constrainedSources {
    let resolution = genericPipeline(source).resolution
    #expect(
      resolution.diagnostics.contains {
        $0.code == "semantic.eligibility.generic-constraints"
      }
    )
  }
}
