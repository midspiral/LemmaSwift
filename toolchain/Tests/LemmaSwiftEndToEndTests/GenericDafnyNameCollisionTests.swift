import LemmaSwiftCompiler
import LemmaSwiftDafny
import LemmaSwiftSwiftFrontend
import Testing

@Test
func rejectsGenericNamesThatCollideWithDafnyTypes() throws {
  for source in [
    """
    //@ pure
    //@ verify
    public func identity<int>(_ value: int) -> int {
      return value
    }
    """,
    """
    //@ pure
    //@ verify
    public func legacy<colemma>(_ value: colemma) -> colemma {
      return value
    }
    """,
    """
    //@ pure
    //@ verify
    public func maybe<Option>(_ value: Option?) -> Option? {
      return value
    }
    """,
  ] {
    let raw = SwiftSourceFrontend().parse(
      source: source,
      sourcePath: "Generic.swift",
      moduleName: "Core"
    )
    let typed = try SemanticResolver(defaultModuleName: "Core")
      .resolveOrThrow(RawExtractionBundle(files: [raw]))
    let verification = try VerificationLowerer().lowerOrThrow(typed)

    #expect(throws: DafnyBackendError.self) {
      _ = try DafnyBackend().emit(verification)
    }
  }
}
