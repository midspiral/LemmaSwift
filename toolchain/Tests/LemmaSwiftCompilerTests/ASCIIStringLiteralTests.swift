import LemmaSwiftCompiler
import Testing

@Test
func plainStringLiteralBoundaryIsNarrowAndExplicit() {
  #expect(ASCII.isPlainStringLiteralValue(""))
  #expect(ASCII.isPlainStringLiteralValue("leftSide 100%"))

  for value in ["café", "line\nfeed", "carriage\rreturn", "quoted\"", "back\\slash"] {
    #expect(!ASCII.isPlainStringLiteralValue(value))
  }
}
