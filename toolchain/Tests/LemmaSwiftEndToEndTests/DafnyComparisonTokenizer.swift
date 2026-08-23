enum DafnyComparisonTokenizer {
  static func tokens(in source: String) -> [String] {
    let characters = Array(source)
    var result: [String] = []
    var index = 0

    while index < characters.count {
      guard let token = nextToken(in: characters, index: &index) else { continue }
      result.append(token)
    }
    return result
  }

  private static func nextToken(
    in characters: [Character],
    index: inout Int
  ) -> String? {
    let character = characters[index]
    if character.isWhitespace {
      index += 1
      return nil
    }
    return token(in: characters, index: &index)
  }

  private static func token(in characters: [Character], index: inout Int) -> String {
    let character = characters[index]
    if isIdentifierStart(character) {
      return readIdentifier(in: characters, index: &index)
    }
    if character.isNumber {
      return readNumber(in: characters, index: &index)
    }
    if character == "\"" || character == "'" {
      return readQuotedLiteral(in: characters, index: &index)
    }
    if let spelling = matchingOperator(in: characters, at: index) {
      index += spelling.count
      return spelling
    }
    index += 1
    return String(character)
  }

  private static func isIdentifierStart(_ character: Character) -> Bool {
    character == "_" || character.isLetter
  }

  private static func isIdentifierContinuation(_ character: Character) -> Bool {
    isIdentifierStart(character) || character.isNumber || character == "'"
  }

  private static func readIdentifier(
    in characters: [Character],
    index: inout Int
  ) -> String {
    let start = index
    repeat {
      index += 1
    } while index < characters.count && isIdentifierContinuation(characters[index])
    return String(characters[start..<index])
  }

  private static func readNumber(
    in characters: [Character],
    index: inout Int
  ) -> String {
    let start = index
    repeat {
      index += 1
    } while index < characters.count && characters[index].isNumber
    return String(characters[start..<index])
  }

  private static func readQuotedLiteral(
    in characters: [Character],
    index: inout Int
  ) -> String {
    let start = index
    let quote = characters[index]
    index += 1
    while index < characters.count {
      if characters[index] == "\\" {
        index = min(index + 2, characters.count)
      } else {
        let closesLiteral = characters[index] == quote
        index += 1
        if closesLiteral { break }
      }
    }
    return String(characters[start..<index])
  }

  private static let operators = [
    "<==>", "==>", "<==", ":=", "::", "<=", ">=", "==", "!=", "&&", "||", "..",
  ]

  private static func matchingOperator(
    in characters: [Character],
    at index: Int
  ) -> String? {
    operators.first { spelling in
      let candidate = Array(spelling)
      guard index + candidate.count <= characters.count else { return false }
      return Array(characters[index..<(index + candidate.count)]) == candidate
    }
  }
}
