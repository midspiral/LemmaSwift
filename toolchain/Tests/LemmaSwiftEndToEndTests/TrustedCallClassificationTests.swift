import LemmaSwiftCompiler
import Testing

@Test
func externCallRetainsTrustedClassificationThroughLowering() throws {
  let result = genericPipeline(
    """
    public protocol Clock {
      //@ extern
      static func tick() -> Int
    }

    //@ pure
    //@ verify
    public func next() -> Int {
      return Clock.tick()
    }
    """
  )

  let typed = try #require(result.resolution.module)
  let lowered = try VerificationLowerer().lowerOrThrow(typed)
  let next = try #require(lowered.functions.first { $0.qualifiedName == "next" })
  guard case .return(let expression?, _) = try #require(next.body.first),
    case .call(_, let kind, _) = expression.kind
  else {
    Issue.record("Expected next() to lower to a direct call return.")
    return
  }
  #expect(kind == .externalContract)
}
