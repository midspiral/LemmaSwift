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
    public func use() -> Int {
      return Service.load()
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
    public func use() -> Int {
      return Service.load()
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
    public func use(_ value: Value) -> Value {
      return Service.identity(value)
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
