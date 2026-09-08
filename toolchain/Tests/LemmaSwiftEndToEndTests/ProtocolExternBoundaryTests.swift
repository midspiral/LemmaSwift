import Testing

@Test
func protocolExternMustBeStaticAndOwnedByAConcreteProtocol() {
  let sources = [
    """
    public protocol Service {
      //@ extern
      func load() -> Int
    }

    //@ pure
    //@ verify
    //@ ensures Service.load() >= 0
    public func use() -> Int {
      return 0
    }
    """,
    """
    public protocol Parent {}
    public protocol Service: Parent {
      //@ extern
      static func load() -> Int
    }

    //@ pure
    //@ verify
    //@ ensures Service.load() >= 0
    public func use() -> Int {
      return 0
    }
    """,
    """
    public struct Value {
      public let marker: Int
    }

    public protocol Service {
      //@ extern
      static func identity(_ value: Self) -> Self
    }

    //@ pure
    //@ verify
    //@ ensures Service.identity(value) == value
    public func use(_ value: Value) -> Value {
      return value
    }
    """,
  ]

  for source in sources {
    let resolution = genericPipeline(source).resolution
    #expect(resolution.module == nil)
    #expect(
      resolution.diagnostics.contains {
        $0.code == "semantic.owner.unsupported-nominal"
      }
    )
  }
}
