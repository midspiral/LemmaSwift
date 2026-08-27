// Byte-level tokeniser for specification text, the first half of the parse stage for
// annotations. It works over UTF-8 bytes rather than Characters so every token span is a
// byte offset the frontend can add straight onto the annotation's own offset.

struct SpecificationLexer {
  private let bytes: [UInt8]
  private var index = 0

  // Longest first: `<=` must not lex as `<` followed by `=`.
  private static let multiByteOperators = [
    "<==>", "!==", "===", "==>", "=>", "<<", "<=", ">=", "&&", "||", "==", "!=",
  ]

  private static let singleSymbols = "()[],:.!<>+-*/%&?"

  init(source: String) {
    bytes = Array(source.utf8)
  }

  /// Lexes the whole input; the returned array always ends with a single `.end` token,
  /// which is what lets the parser's cursor stop moving instead of running off the array.
  mutating func lex() throws -> [SpecificationToken] {
    var tokens: [SpecificationToken] = []

    while true {
      skipWhitespace()
      guard index < bytes.count else {
        tokens.append(SpecificationToken(kind: .end, start: index, end: index))
        return tokens
      }
      tokens.append(try lexToken())
    }
  }

  /// Dispatches on the byte under the cursor, which `lex` has already established is
  /// present and not whitespace. Every arm leaves the cursor just past its token, and
  /// the two `nil`-returning arms leave it untouched so the final throw still reports
  /// the offending byte.
  private mutating func lexToken() throws -> SpecificationToken {
    let byte = bytes[index]

    if ASCII.isIdentifierStart(byte) { return lexWord() }
    if ASCII.isDigit(byte) { return try lexInteger() }
    if byte == ascii("\\") { return try lexResult() }
    if byte == ascii("\"") { return try lexString() }
    if let operatorToken = lexMultiByteOperator() { return operatorToken }
    if let symbolToken = lexSingleSymbol() { return symbolToken }

    throw SpecificationParseError(
      message: "Unexpected character in specification", utf8Offset: index)
  }

  private mutating func lexWord() -> SpecificationToken {
    let start = index
    index += 1
    while index < bytes.count, ASCII.isIdentifierContinue(bytes[index]) {
      index += 1
    }
    let value = string(from: start, to: index)
    return SpecificationToken(kind: wordKind(value), start: start, end: index)
  }

  /// `nil`, `undefined`, `true` and `false` are reserved; every other word is an identifier.
  ///
  /// Absence has two spellings on purpose. `nil` is what a Swift author writes on the next line
  /// of the same function; `undefined` is what a contract ported from LemmaScript says, and it
  /// has to keep meaning what it meant.
  private func wordKind(_ value: String) -> SpecificationTokenKind {
    switch value {
    case "undefined", "nil": return .undefined
    case "true", "false": return .boolean(value)
    default: return .identifier(value)
    }
  }

  private mutating func lexInteger() throws -> SpecificationToken {
    let start = index
    index += 1
    while index < bytes.count, ASCII.isDigit(bytes[index]) || bytes[index] == ascii("_") {
      index += 1
    }
    let spelling = string(from: start, to: index)
    guard let value = ASCII.normalizedDecimalDigits(spelling) else {
      throw SpecificationParseError(
        message: "Integer separators must appear between decimal digits",
        utf8Offset: start
      )
    }
    return SpecificationToken(
      kind: .integer(value), start: start, end: index)
  }

  /// `\result` is the only escaped name in the grammar, so a mistyped one is rejected
  /// here rather than lexing as a backslash followed by an identifier.
  private mutating func lexResult() throws -> SpecificationToken {
    let start = index
    let expected = Array("\\result".utf8)
    guard bytes[index...].starts(with: expected) else {
      throw SpecificationParseError(
        message: "Unknown escaped specification identifier", utf8Offset: start)
    }
    index += expected.count
    return SpecificationToken(kind: .result, start: start, end: index)
  }

  /// Nil, with the cursor unmoved, when no multi-byte operator starts here.
  private mutating func lexMultiByteOperator() -> SpecificationToken? {
    let start = index
    guard
      let matched = Self.multiByteOperators.first(where: {
        bytes[index...].starts(with: Array($0.utf8))
      })
    else { return nil }
    index += matched.utf8.count
    return SpecificationToken(kind: .symbol(matched), start: start, end: index)
  }

  /// Nil, with the cursor unmoved, when the byte is not a punctuation symbol.
  private mutating func lexSingleSymbol() -> SpecificationToken? {
    let start = index
    let byte = bytes[index]
    guard Self.singleSymbols.utf8.contains(byte) else { return nil }
    index += 1
    return SpecificationToken(
      kind: .symbol(String(UnicodeScalar(byte))), start: start, end: index)
  }

  /// A string runs to its closing quote or to the end of the input, and the escape
  /// decision is the only part with a life of its own — the rest is one cursor walk whose
  /// three exits (closing quote, escape, plain byte) only make sense read together.
  private mutating func lexString() throws -> SpecificationToken {
    let start = index
    index += 1
    var value: [UInt8] = []

    while index < bytes.count {
      let byte = bytes[index]
      index += 1

      if byte == ascii("\"") {
        return SpecificationToken(
          kind: .string(String(decoding: value, as: UTF8.self)),
          start: start,
          end: index
        )
      }

      if byte == ascii("\\") {
        let escapedByte = try lexStringEscape()
        value.append(escapedByte)
      } else {
        value.append(byte)
      }
    }

    throw SpecificationParseError(message: "Unterminated string literal", utf8Offset: start)
  }

  /// The byte an escape sequence stands for. Called with the cursor just past the
  /// backslash, and leaves it just past the escaped byte.
  private mutating func lexStringEscape() throws -> UInt8 {
    guard index < bytes.count else {
      throw SpecificationParseError(message: "Unterminated string escape", utf8Offset: index)
    }
    let escaped = bytes[index]
    index += 1

    // Escape byte -> the byte it stands for: n, r, t, backslash, double quote.
    switch escaped {
    case 110: return 10
    case 114: return 13
    case 116: return 9
    case 92: return 92
    case 34: return 34
    default:
      throw SpecificationParseError(message: "Unsupported string escape", utf8Offset: index - 1)
    }
  }

  private mutating func skipWhitespace() {
    // 32, 9, 10, 13 are space, tab, newline, carriage return.
    while index < bytes.count,
      bytes[index] == 32 || bytes[index] == 9 || bytes[index] == 10 || bytes[index] == 13
    {
      index += 1
    }
  }

  private func string(from start: Int, to end: Int) -> String {
    String(decoding: bytes[start..<end], as: UTF8.self)
  }

  private func ascii(_ character: Character) -> UInt8 {
    String(character).utf8.first!
  }
}
