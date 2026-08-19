public enum WordGamePhase: Equatable, Sendable {
  case idle
  case loading
  case playing
  case won
  case lost
}

public struct WordGameState: Equatable, Sendable {
  public internal(set) var phase: WordGamePhase
  public internal(set) var evaluations: [GuessEvaluation]
  public internal(set) var currentGuess: String
  public internal(set) var isSubmitting: Bool
  public internal(set) var route: WordGameRoute?
  public internal(set) var presentedError: WordGameError?

  internal var puzzle: WordPuzzle?
  internal var requestID: Int

  public var wordLength: Int {
    puzzle?.wordLength ?? WordRules.wordLength
  }

  public var maximumAttempts: Int {
    puzzle?.maximumAttempts ?? WordRules.maximumAttempts
  }

  public var attemptNumber: Int {
    switch phase {
    case .won, .lost:
      return evaluations.count
    case .idle, .loading, .playing:
      return WordRules.attemptNumber(completed: evaluations.count, maximum: maximumAttempts)
    }
  }

  public var canSubmit: Bool {
    phase == .playing && !isSubmitting && currentGuess.count == wordLength
  }

  public var canEditGuess: Bool {
    phase == .playing && !isSubmitting
  }

  public init(
    phase: WordGamePhase = .idle,
    evaluations: [GuessEvaluation] = [],
    currentGuess: String = "",
    isSubmitting: Bool = false,
    route: WordGameRoute? = nil,
    presentedError: WordGameError? = nil
  ) {
    self.phase = phase
    self.evaluations = evaluations
    self.currentGuess = currentGuess
    self.isSubmitting = isSubmitting
    self.route = route
    self.presentedError = presentedError
    puzzle = nil
    requestID = 0
  }

  //@ contract Returns the strongest mark previously assigned to the normalized letter.
  //@ contract Not yet machine-checked: outside the verified subset.
  //@ ensures \result === "correct" <==> evaluations.some((evaluation) => evaluation.letters.some((entry) => entry.letter === letter.toUpperCase() && entry.mark === "correct"))
  //@ ensures \result === "present" <==> !evaluations.some((evaluation) => evaluation.letters.some((entry) => entry.letter === letter.toUpperCase() && entry.mark === "correct")) && evaluations.some((evaluation) => evaluation.letters.some((entry) => entry.letter === letter.toUpperCase() && entry.mark === "present"))
  //@ ensures \result === "absent" <==> !evaluations.some((evaluation) => evaluation.letters.some((entry) => entry.letter === letter.toUpperCase() && (entry.mark === "correct" || entry.mark === "present"))) && evaluations.some((evaluation) => evaluation.letters.some((entry) => entry.letter === letter.toUpperCase() && entry.mark === "absent"))
  //@ ensures \result === undefined <==> !evaluations.some((evaluation) => evaluation.letters.some((item) => item.letter === letter.toUpperCase()))
  public func keyboardMark(for letter: String) -> LetterMark? {
    let normalizedLetter = letter.uppercased()

    return
      evaluations
      .flatMap(\.letters)
      .filter { $0.letter == normalizedLetter }
      .map(\.mark)
      .max { lhs, rhs in lhs.rawValue < rhs.rawValue }
  }
}
