import Testing

@testable import LemmaSwiftCLI

@Test
func rejectsDafnyArgumentsThatCouldOverrideTrackedProjectSemantics() {
  #expect(throws: CommandError.self) {
    _ = try Options.parse(["--dafny-arg", "--unicode-char:false"])
  }
}
