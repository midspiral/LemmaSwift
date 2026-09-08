import LemmaSwiftCompiler
import Testing

@Test
func externDeclarationRetainsTrustedClassificationThroughLowering() throws {
  let result = genericPipeline(
    """
    public protocol Clock {
      //@ extern
      static func tick() -> Int
    }

    //@ pure
    //@ verify
    //@ ensures Clock.tick() >= 0
    public func next() -> Int {
      return 0
    }
    """
  )

  let typed = try #require(result.resolution.module)
  let lowered = try VerificationLowerer().lowerOrThrow(typed)
  let clock = try #require(lowered.functions.first { $0.qualifiedName == "Clock.tick" })
  #expect(clock.isTrusted)
  #expect(clock.body.isEmpty)
}
