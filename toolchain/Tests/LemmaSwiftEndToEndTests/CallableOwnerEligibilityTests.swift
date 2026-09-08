import Testing

@Test
func rejectsCallablesOwnedByClassesAndClassOrProtocolExtensions() {
  let unsupportedOwners = [
    """
    public class Host {
      //@ pure
      //@ verify
      public static func identity(_ value: Int) -> Int {
        return value
      }
    }
    """,
    """
    public class Host {}

    extension Host {
      //@ pure
      //@ verify
      public static func identity(_ value: Int) -> Int {
        return value
      }
    }
    """,
    """
    public protocol Service {}

    extension Service {
      //@ pure
      //@ verify
      public static func identity(_ value: Int) -> Int {
        return value
      }
    }
    """,
  ]

  for source in unsupportedOwners {
    let resolution = genericPipeline(source).resolution
    #expect(
      resolution.diagnostics.contains {
        $0.code == "semantic.owner.unsupported-nominal"
      }
    )
    #expect(resolution.module == nil)
  }
}

@Test
func preservesConcreteProtocolExternRequirementsAsTheTrustBoundary() {
  let result = genericPipeline(
    """
    public protocol Clock {
      //@ extern
      //@ ensures \\result >= 0
      static func tick() -> Int
    }

    //@ pure
    //@ verify
    //@ ensures \\result >= 0
    //@ ensures Clock.tick() >= 0
    public func next() -> Int {
      return 0
    }
    """
  )

  #expect(result.resolution.module != nil)
  #expect(!result.resolution.diagnostics.contains { $0.severity == .error })
  #expect(result.dafny?.contains("function {:axiom} Clock_tick(): int") == true)
}

@Test
func permitsConcreteValueTypesNestedInsideNongenericClasses() {
  let result = genericPipeline(
    """
    public class Namespace {
      public struct Value {
        public let marker: Int

        //@ pure
        //@ verify
        public static func identity(_ value: Int) -> Int {
          return value
        }
      }
    }
    """
  )

  #expect(result.resolution.module != nil)
  #expect(!result.resolution.diagnostics.contains { $0.severity == .error })
  #expect(result.dafny?.contains("function Namespace_Value_identity") == true)
}

@Test
func rejectsCallablesOwnedByNongenericActors() {
  let resolution = genericPipeline(
    """
    public actor Worker {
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
      $0.code == "semantic.owner.unsupported-nominal"
    }
  )
}
