import Foundation

public enum WordRules {
  public static let wordLength = 5
  public static let maximumAttempts = 6

  //@ contract Returns no value or the trimmed input as five ASCII A-Z characters.
  //@ pure
  //@ contract Not yet machine-checked: outside the verified subset.
  //@ ensures \result !== undefined ==> \result.length === WordRules.wordLength
  //@ ensures \result !== undefined ==> forall(i, 0 <= i && i < \result.length ==> 65 <= \result.charCodeAt(i) && \result.charCodeAt(i) <= 90)
  public static func normalizedWord(_ value: String) -> String? {
    guard let codes = ASCIIWordScoring.normalizedWordCodes(value) else {
      return nil
    }

    return String(decoding: codes, as: UTF8.self)
  }
}

public struct WordPuzzle: Equatable, Sendable {
  public let id: UUID
  public let answer: String
  public let maximumAttempts: Int

  public var wordLength: Int { answer.count }

  //@ contract Initializes a normalized five-letter puzzle, or throws invalidPuzzle for invalid input.
  public init(
    id: UUID = UUID(),
    answer: String,
    maximumAttempts: Int = WordRules.maximumAttempts
  ) throws(WordGameError) {
    guard let normalizedAnswer = WordRules.normalizedWord(answer),
      maximumAttempts > 0
    else {
      throw .invalidPuzzle
    }

    self.id = id
    self.answer = normalizedAnswer
    self.maximumAttempts = maximumAttempts
  }
}

public enum LetterMark: Int, Equatable, Hashable, Sendable {
  case absent = 0
  case present = 1
  case correct = 2
}

public struct LetterEvaluation: Equatable, Sendable {
  public let letter: String
  public let mark: LetterMark

  public init(letter: String, mark: LetterMark) {
    self.letter = letter
    self.mark = mark
  }
}

public struct GuessEvaluation: Equatable, Sendable {
  public let guess: String
  public let letters: [LetterEvaluation]

  //@ contract Is true exactly when every evaluated letter is in the correct position.
  //@ contract Not yet machine-checked: outside the verified subset.
  //@ ensures \result <==> letters.every((entry) => entry.mark === "correct")
  public var isCorrect: Bool {
    letters.allSatisfy { $0.mark == .correct }
  }

  public init(guess: String, letters: [LetterEvaluation]) {
    self.guess = guess
    self.letters = letters
  }
}

public struct GameResult: Equatable, Sendable {
  public let puzzleID: UUID
  public let answer: String
  public let won: Bool
  public let attempts: Int
  public let maximumAttempts: Int

  public init(
    puzzleID: UUID,
    answer: String,
    won: Bool,
    attempts: Int,
    maximumAttempts: Int
  ) {
    self.puzzleID = puzzleID
    self.answer = answer
    self.won = won
    self.attempts = attempts
    self.maximumAttempts = maximumAttempts
  }
}
