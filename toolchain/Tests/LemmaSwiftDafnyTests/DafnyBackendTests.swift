import LemmaSwiftCompiler
import LemmaSwiftDafny
import Testing

@Test
func pinsDafnyAndRefusesToSkipSemanticLowering() {
  #expect(DafnyBackend.supportedDafnyVersion == "4.11.0")
  #expect(throws: DafnyBackendError.self) {
    _ = try DafnyBackend().emit(
      VerificationModule(name: "Core", sourceHashes: [])
    )
  }
}
