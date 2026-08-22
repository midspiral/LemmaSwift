// ASCII classification shared by the two hand-written lexers: the specification
// grammar in Annotations/ and the Swift-body grammar in Semantics/.
// Identifier spelling is a lexical fact both languages agree on, which is why it is
// shared — unlike operator precedence, which each grammar deliberately owns itself.
enum ASCII {
  static func isDigit(_ byte: UInt8) -> Bool {
    byte >= 48 && byte <= 57
  }

  static func isIdentifierStart(_ byte: UInt8) -> Bool {
    (byte >= 65 && byte <= 90) || (byte >= 97 && byte <= 122) || byte == 95
  }

  static func isIdentifierContinue(_ byte: UInt8) -> Bool {
    isIdentifierStart(byte) || isDigit(byte)
  }

  /// Whether `text` is spelled as a legal ASCII identifier. Empty text is not.
  static func isIdentifier(_ text: String) -> Bool {
    guard let first = text.utf8.first, isIdentifierStart(first) else { return false }
    return text.utf8.dropFirst().allSatisfy(isIdentifierContinue)
  }

  /// Returns the digits in a decimal integer literal, removing Swift-style `_`
  /// separators. Separators must sit between digits, so this helper also keeps the
  /// specification lexer and the Swift-body parser in agreement about valid spelling.
  static func normalizedDecimalDigits(_ text: String) -> String? {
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
}
