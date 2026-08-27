import LemmaSwiftCompiler
import Testing

@Test
func plainStringLiteralBoundaryIsNarrowAndExplicit() {
  #expect(ASCII.isPlainStringLiteralValue(""))
  #expect(ASCII.isPlainStringLiteralValue(" !#$%&'()*+,-./09:;<=>?@AZ[]^_`az{|}~"))

  for value in [
    "\t", "\n", "\r", "\u{7F}", "café", "quoted\"", "back\\slash",
  ] {
    #expect(!ASCII.isPlainStringLiteralValue(value))
  }
}
