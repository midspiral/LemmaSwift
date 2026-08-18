import Foundation

public enum WordRules {
  public static let wordLength = 5
  public static let maximumAttempts = 6

  public static func normalizedWord(_ value: String) -> String? {
    //@ contract Returns no value or the trimmed, uppercased input as five ASCII A-Z characters.
    //@ verify
    //@ ensures \result !== undefined ==> \result.length === WordRules.wordLength
    //@ ensures \result !== undefined ==> \result === value.trim().toUpperCase()
    //@ ensures \result !== undefined ==> forall(i, 0 <= i && i < \result.length ==> 65 <= \result.charCodeAt(i) && \result.charCodeAt(i) <= 90)
    let normalized =
      value
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .uppercased()

    guard normalized.count == wordLength else {
      return nil
    }

    let scalars = normalized.unicodeScalars
    guard scalars.count == wordLength,
      scalars.allSatisfy({ scalar in
        scalar.value >= 65 && scalar.value <= 90
      })
    else {
      return nil
    }

    return normalized
  }
}

public struct WordPuzzle: Equatable, Sendable {
  public let id: UUID
  public let answer: String
  public let maximumAttempts: Int

  public var wordLength: Int { answer.count }

  public init(
    id: UUID = UUID(),
    answer: String,
    maximumAttempts: Int = WordRules.maximumAttempts
  ) throws(WordGameError) {
    //@ contract Initializes a normalized five-letter puzzle, or throws invalidPuzzle for invalid input.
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

  public var isCorrect: Bool {
    //@ contract Is true exactly when every evaluated letter is in the correct position.
    //@ verify
    //@ ensures \result <==> letters.every((entry) => entry.mark === "correct")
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
