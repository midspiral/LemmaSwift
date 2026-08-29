// ASCII classification shared by the two hand-written lexers: the specification
// grammar in Annotations/ and the Swift-body grammar in Semantics/.
// Identifier spelling is a lexical fact both languages agree on, which is why it is
// shared — unlike operator precedence, which each grammar deliberately owns itself.
public enum ASCII {
  /// The one decimal magnitude that does not fit in `Int64` but does form a valid `Int64`
  /// literal when Swift applies a directly adjacent prefix minus.
  private static let int64MinimumMagnitude = "9223372036854775808"

  public static func isDigit(_ byte: UInt8) -> Bool {
    byte >= 48 && byte <= 57
  }

  public static func isIdentifierStart(_ byte: UInt8) -> Bool {
    (byte >= 65 && byte <= 90) || (byte >= 97 && byte <= 122) || byte == 95
  }

  public static func isIdentifierContinue(_ byte: UInt8) -> Bool {
    isIdentifierStart(byte) || isDigit(byte)
  }

  /// Whether `text` is spelled as a legal ASCII identifier. Empty text is not.
  public static func isIdentifier(_ text: String) -> Bool {
    guard let first = text.utf8.first, isIdentifierStart(first) else { return false }
    return text.utf8.dropFirst().allSatisfy(isIdentifierContinue)
  }

  /// Whether a decoded value can be emitted as the deliberately narrow literal form admitted by
  /// the verifier: printable single-line ASCII with no character that would need escaping.
  /// Empty strings are valid. This is narrower than the ASCII model for String parameters; it
  /// keeps literal construction exact until Swift and Dafny escape semantics are modelled.
  /// Whether every scalar of `text` is inside the verified text domain: ASCII, excluding
  /// carriage return. This is the value boundary of the `asciiNoCR` profile — on it, Swift's
  /// equality is sequence equality and every scalar is one grapheme cluster.
  public static func isTextDomainValue(_ text: String) -> Bool {
    text.utf8.allSatisfy { $0 < 128 && $0 != 13 }
  }

  public static func isPlainStringLiteralValue(_ text: String) -> Bool {
    text.utf8.allSatisfy { byte in
      byte >= 32 && byte < 127 && byte != 34 && byte != 92
    }
  }

  /// Returns the digits in a decimal integer literal, removing Swift-style `_`
  /// separators. Separators must sit between digits, so this helper also keeps the
  /// specification lexer and the Swift-body parser in agreement about valid spelling.
  public static func normalizedDecimalDigits(_ text: String) -> String? {
    let bytes = Array(text.utf8)
    guard let first = bytes.first, let last = bytes.last,
      isDigit(first), isDigit(last)
    else { return nil }

    for index in bytes.indices where bytes[index] == 95 {
      guard index > bytes.startIndex, index < bytes.index(before: bytes.endIndex),
        isDigit(bytes[index - 1]), isDigit(bytes[index + 1])
      else { return nil }
    }
    guard bytes.allSatisfy({ isDigit($0) || $0 == 95 }) else { return nil }
    return String(decoding: bytes.filter { $0 != 95 }, as: UTF8.self)
  }

  /// Whether `text` is the positive magnitude in Swift's direct `Int64.min` literal spelling.
  /// Keeping this beside decimal normalization makes body and specification parsing accept the
  /// same underscore-grouped forms without admitting any other out-of-range magnitude.
  public static func isInt64MinimumMagnitude(_ text: String) -> Bool {
    normalizedDecimalDigits(text) == int64MinimumMagnitude
  }
}
