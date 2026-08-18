public enum ASCIIWordScoring {
  public struct Evaluation: Equatable, Sendable {
    public let guess: [UInt8]
    public let marks: [LetterMark]

    public init(guess: [UInt8], marks: [LetterMark]) {
      self.guess = guess
      self.marks = marks
    }

    //@ contract Is true exactly when every evaluated mark is correct.
    //@ pure
    //@ contract Not yet machine-checked: outside the verified subset.
    //@ ensures \result <==> marks.every((mark) => mark === "correct")
    public var isCorrect: Bool {
      marks.allSatisfy { $0 == .correct }
    }
  }

  //@ contract Returns the trimmed input as five ASCII uppercase letter codes.
  //@ pure
  //@ contract Not yet machine-checked: outside the verified subset.
  //@ ensures \result !== undefined ==> \result.length === WordRules.wordLength
  //@ ensures \result !== undefined ==> forall(i, 0 <= i && i < \result.length ==> 65 <= \result[i] && \result[i] <= 90)
  public static func normalizedWordCodes(_ value: String) -> [UInt8]? {
    let characters = Array(value)
    var lowerBound = characters.startIndex
    var upperBound = characters.endIndex

    while lowerBound < upperBound, characters[lowerBound].isWhitespace {
      lowerBound += 1
    }

    while upperBound > lowerBound, characters[upperBound - 1].isWhitespace {
      upperBound -= 1
    }

    guard upperBound - lowerBound == WordRules.wordLength else {
      return nil
    }

    var codes: [UInt8] = []
    codes.reserveCapacity(WordRules.wordLength)

    for character in characters[lowerBound..<upperBound] {
      guard character.unicodeScalars.count == 1,
        let scalar = character.unicodeScalars.first,
        let code = uppercaseASCIICode(for: scalar)
      else {
        return nil
      }

      codes.append(code)
    }

    return codes
  }

  //@ contract Scores exact matches first, then consumes each unmatched answer letter at most once.
  //@ pure
  //@ contract Not yet machine-checked: outside the verified subset.
  //@ requires guess.length === WordRules.wordLength
  //@ requires answer.length === WordRules.wordLength
  //@ requires forall(i, 0 <= i && i < guess.length ==> 65 <= guess[i] && guess[i] <= 90)
  //@ requires forall(i, 0 <= i && i < answer.length ==> 65 <= answer[i] && answer[i] <= 90)
  //@ ensures \result.guess === guess
  //@ ensures \result.marks.length === WordRules.wordLength
  //@ ensures \result.isCorrect <==> guess === answer
  //@ ensures forall(i, 0 <= i && i < \result.marks.length ==> (\result.marks[i] === "correct" <==> guess[i] === answer[i]))
  public static func evaluate(guess: [UInt8], against answer: [UInt8]) -> Evaluation {
    var marks = Array(repeating: LetterMark.absent, count: WordRules.wordLength)
    var unmatchedAnswerCounts: [UInt8: Int] = [:]

    for index in answer.indices {
      if guess[index] == answer[index] {
        marks[index] = .correct
      } else {
        unmatchedAnswerCounts[answer[index], default: 0] += 1
      }
    }

    for index in guess.indices where marks[index] != .correct {
      let code = guess[index]
      guard let remainingCount = unmatchedAnswerCounts[code],
        remainingCount > 0
      else {
        continue
      }

      marks[index] = .present
      unmatchedAnswerCounts[code] = remainingCount - 1
    }

    return Evaluation(guess: guess, marks: marks)
  }

  private static func uppercaseASCIICode(for scalar: Unicode.Scalar) -> UInt8? {
    let value = scalar.value
    if value >= 65 && value <= 90 {
      return UInt8(value)
    }

    if value >= 97 && value <= 122 {
      return UInt8(value - 32)
    }

    return nil
  }
}
