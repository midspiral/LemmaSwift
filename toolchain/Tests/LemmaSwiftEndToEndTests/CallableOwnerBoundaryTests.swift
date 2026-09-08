import Testing

@Test
func moduleNamedOwnerIsNotMistakenForAModuleQualifier() {
  let resolution = genericPipeline(
    """
    public struct Core {
      public struct Counter<Element> {}
    }

    public struct Counter {}

    extension Core.Counter {
      //@ pure
      //@ verify
      public static func identity(_ value: Int) -> Int {
        return value
      }
    }
    """
  ).resolution

  #expect(resolution.module == nil)
  #expect(
    resolution.diagnostics.contains {
      $0.code == "semantic.generics.unsupported-owner"
    }
  )
}

@Test
func moduleQualifiedExtensionSpellingFailsClosedWithoutAnExactLocalOwner() {
  let resolution = genericPipeline(
    """
    public struct Counter {}

    extension Core.Counter {
      //@ pure
      //@ verify
      public static func identity(_ value: Int) -> Int {
        return value
      }
    }
    """
  ).resolution

  #expect(resolution.module == nil)
  #expect(
    resolution.diagnostics.contains {
      $0.code == "semantic.generics.unproven-extension-owner"
    }
  )
}

@Test
func preservesConcreteProtocolExternsNestedInNongenericClasses() {
  let result = genericPipeline(
    """
    public class Namespace {
      public protocol Clock {
        //@ extern
        //@ ensures \\result >= 0
        static func tick() -> Int
      }
    }

    //@ pure
    //@ verify
    //@ ensures \\result >= 0
    //@ ensures Namespace.Clock.tick() >= 0
    public func next() -> Int {
      return 0
    }
    """
  )

  #expect(result.resolution.module != nil)
  #expect(!result.resolution.diagnostics.contains { $0.severity == .error })
  #expect(result.dafny?.contains("function {:axiom} Namespace_Clock_tick(): int") == true)
}

@Test
func rejectsExecutableMembersDeclaredDirectlyOnProtocols() {
  let resolution = genericPipeline(
    """
    public protocol Service {
      //@ pure
      //@ verify
      static func identity(_ value: Int) -> Int {
        return value
      }
    }
    """
  ).resolution

  #expect(resolution.module == nil)
  #expect(
    resolution.diagnostics.contains {
      $0.code == "semantic.owner.unsupported-nominal"
    }
  )
}

@Test
func ordinaryAssociatedTypeScopeCannotCaptureASameNamedModuleNominal() {
  let resolution = genericPipeline(
    """
    public struct Element {
      public let marker: Int
    }

    public protocol Service {
      associatedtype Element

      //@ extern
      static func identity(_ value: Element) -> Element
    }

    //@ pure
    //@ verify
    //@ ensures Service.identity(value) == value
    public func use(_ value: Element) -> Element {
      return value
    }
    """
  ).resolution

  #expect(resolution.module == nil)
  #expect(
    resolution.diagnostics.contains {
      $0.code == "semantic.generics.unsupported-owner"
    }
  )
}

@Test
func inactiveConditionalNominalCannotProveAnExtensionOwnerConcrete() {
  let resolution = genericPipeline(
    """
    #if false
    public struct Array {}
    #endif

    extension Array {
      //@ pure
      //@ verify
      public static func identity(_ value: Int) -> Int {
        return value
      }
    }
    """
  ).resolution

  #expect(resolution.module == nil)
  #expect(
    resolution.diagnostics.contains {
      $0.code == "semantic.generics.unproven-extension-owner"
    }
  )
}
