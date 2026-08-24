// Known-answer vectors for the digest wrapper. The SHA-256 values are NIST's; what these pin is
// ours — the UTF-8 hashing rule and the lowercase-hex spelling, both of which are embedded in
// committed IR and proof manifests. A change in either silently invalidates every recorded
// freshness hash, so it must fail here first.

import LemmaSwiftHashing
import Testing

@Test
func matchesTheStandardKnownAnswerVectors() {
  #expect(
    SourceDigest.sha256("")
      == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
  )
  #expect(
    SourceDigest.sha256("abc")
      == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
  )
  #expect(
    SourceDigest.sha256("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq")
      == "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1"
  )
  #expect(
    SourceDigest.sha256(String(repeating: "a", count: 1_000_000))
      == "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0"
  )
}

@Test
func hashesTheUTF8EncodingOfNonASCIIText() {
  // One multi-byte scalar, so a future change from UTF-8 to any other encoding fails loudly.
  #expect(SourceDigest.sha256("é") == SourceDigest.sha256(bytes: [0xC3, 0xA9]))
}

@Test
func spellsTheDigestAsZeroPaddedLowercaseHex() {
  let digest = SourceDigest.sha256("abc")
  #expect(digest.count == 64)
  #expect(digest == digest.lowercased())
}
