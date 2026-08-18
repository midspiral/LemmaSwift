// The content hash stamped on every extracted source file. It must stay a standard
// SHA-256 so extracted IR is reproducible across machines and toolchain versions.

import LemmaSwiftCompiler
import Testing

@Test
func computesStandardSHA256() {
  #expect(
    SourceDigest.sha256("abc")
      == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
  )
}
