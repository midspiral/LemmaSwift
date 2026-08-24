// Content hashing used to stamp extracted IR and to decide whether a generated proof has gone
// stale. The digest is swift-crypto's SHA-256 — CryptoKit's open-source, cross-platform sibling —
// rather than a hand-written compression loop: a freshness hash earns nothing from a private
// implementation, and the standard one removes 120 lines from the code a reader has to trust.
//
// This target exists so the digest's crypto dependency stays out of `LemmaSwiftCompiler`, whose
// IR, resolution, and lowering remain pure data transforms with no dependencies at all.

import Crypto

public enum SourceDigest {
  /// Hashes the UTF-8 encoding, so the digest of a source file depends only on its
  /// characters and never on how the `String` happened to be stored.
  public static func sha256(_ source: String) -> String {
    sha256(bytes: Array(source.utf8))
  }

  /// Returns the digest as lowercase hexadecimal; callers embed this spelling directly in
  /// IR and proof manifests, so the case and zero-padding are part of the output format.
  public static func sha256(bytes: [UInt8]) -> String {
    SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
  }
}
