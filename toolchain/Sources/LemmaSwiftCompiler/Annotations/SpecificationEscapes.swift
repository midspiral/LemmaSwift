// The escape grammar of specification string literals, decoded as Swift's compiler decodes the
// same spellings in a body — including `\u{...}`, one to eight hex digits naming a Unicode
// scalar, which reaches the literal as that scalar's UTF-8 bytes. Kept beside the lexer rather
// than inside it so the byte-level tokeniser stays a dispatch table.

enum SpecificationEscapes {
  /// The bytes the escape at the start of `bytes` stands for — n, r, t, backslash, double quote,
  /// or `\u{...}` — with the number of bytes consumed; nil for a spelling the grammar lacks.
  static func decode(_ bytes: ArraySlice<UInt8>) -> (utf8: [UInt8], consumed: Int)? {
    guard let escaped = bytes.first else { return nil }
    switch escaped {
    case 110: return ([10], 1)
    case 114: return ([13], 1)
    case 116: return ([9], 1)
    case 92: return ([92], 1)
    case 34: return ([34], 1)
    case 117: return unicodeScalar(at: bytes.dropFirst()).map { ($0.utf8, $0.consumed + 1) }
    default: return nil
    }
  }

  /// The bytes of the scalar named by `{XXXX}` at the start of `bytes`, with the number of bytes
  /// consumed; nil when the spelling is not a well-formed scalar escape.
  private static func unicodeScalar(at bytes: ArraySlice<UInt8>) -> (utf8: [UInt8], consumed: Int)? {
    guard bytes.first == 123 else { return nil }  // {
    let digits = bytes.dropFirst().prefix { $0 != 125 }  // up to }
    guard !digits.isEmpty, digits.count <= 8, digits.endIndex < bytes.endIndex,
      let value = UInt32(String(decoding: digits, as: UTF8.self), radix: 16),
      let scalar = Unicode.Scalar(value)
    else { return nil }
    return (Array(scalar.utf8), digits.count + 2)
  }
}
