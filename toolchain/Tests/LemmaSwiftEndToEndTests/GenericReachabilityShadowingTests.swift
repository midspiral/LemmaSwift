import Testing

@Test
func genericMetatypeShadowingDoesNotPullInASameNamedExternalCallable() {
  let resolution = genericPipeline(
    """
    public protocol Service {
      //@ extern
      public static func load(_ value: Int) async -> Int
    }

    //@ pure
    //@ verify
    public func shadowed<Service>(_ witness: Service, _ value: Int) -> Int {
      return Service.load(value)
    }
    """
  ).resolution

  #expect(Set(resolution.diagnostics.map(\.code)) == ["semantic.generics.metatype-unsupported"])
}
