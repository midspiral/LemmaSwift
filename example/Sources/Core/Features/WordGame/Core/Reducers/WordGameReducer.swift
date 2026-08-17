public struct WordGameReducer: Sendable {
  public init() {}

  // @annotation(
  //   invariant: state.currentGuess.count <= state.wordLength,
  //   invariant: state.evaluations.count <= state.maximumAttempts,
  //   invariant: state.isSubmitting => (state.phase == .playing && state.puzzle != nil),
  //   ensures: isStaleResponse(action, old(state).requestID) => state == old(state),
  //   ensures: state.phase == .won => state.evaluations.last?.isCorrect == true,
  //   ensures: state.phase == .lost => state.evaluations.count == state.maximumAttempts
  // )
  public func reduce(
    into state: inout WordGameState,
    action: WordGameAction
  ) -> WordGameEffect? {
    switch action {
    case .appeared:
      guard state.phase == .idle, state.puzzle == nil else {
        return nil
      }

      return beginNewGame(into: &state)

    case .retryTapped, .newGameTapped:
      return beginNewGame(into: &state)

    case .puzzleLoaded(let requestID, let puzzle):
      guard requestID == state.requestID else {
        return nil
      }

      state.puzzle = puzzle
      state.phase = .playing
      state.presentedError = nil
      return nil

    case .puzzleLoadFailed(let requestID, let error):
      guard requestID == state.requestID else {
        return nil
      }

      state.phase = .idle
      state.presentedError = error
      return nil

    case .letterTapped(let letter):
      guard state.canEditGuess,
        state.currentGuess.count < state.wordLength,
        let normalizedLetter = normalizedLetter(letter)
      else {
        return nil
      }

      state.currentGuess.append(normalizedLetter)
      return nil

    case .deleteTapped:
      guard state.canEditGuess, !state.currentGuess.isEmpty else {
        return nil
      }

      state.currentGuess.removeLast()
      return nil

    case .submitTapped:
      guard state.phase == .playing else {
        return nil
      }

      guard state.currentGuess.count == state.wordLength else {
        state.presentedError = .incompleteGuess(
          requiredLength: state.wordLength
        )
        return nil
      }

      guard !state.isSubmitting else {
        return nil
      }

      state.isSubmitting = true
      return .validateGuess(
        requestID: state.requestID,
        guess: state.currentGuess
      )

    case .guessValidated(let requestID, let guess):
      guard requestID == state.requestID,
        state.isSubmitting,
        state.currentGuess == guess,
        let puzzle = state.puzzle
      else {
        return nil
      }

      do {
        let evaluation = try GuessScorer.evaluate(
          guess: guess,
          against: puzzle
        )
        state.evaluations.append(evaluation)
        state.currentGuess = ""
        state.isSubmitting = false

        if evaluation.isCorrect {
          finishGame(into: &state, puzzle: puzzle, won: true)
        } else if state.evaluations.count >= puzzle.maximumAttempts {
          finishGame(into: &state, puzzle: puzzle, won: false)
        }
      } catch {
        state.isSubmitting = false
        state.presentedError = error
      }

      return nil

    case .guessValidationFailed(let requestID, let error):
      guard requestID == state.requestID, state.isSubmitting else {
        return nil
      }

      state.isSubmitting = false
      state.presentedError = error
      return nil

    case .helpTapped:
      state.route = .help
      return nil

    case .routeDismissed:
      state.route = nil
      return nil

    case .errorDismissed:
      state.presentedError = nil
      return nil
    }
  }

  private func beginNewGame(into state: inout WordGameState) -> WordGameEffect {
    state.requestID &+= 1
    state.puzzle = nil
    state.phase = .loading
    state.evaluations = []
    state.currentGuess = ""
    state.isSubmitting = false
    state.route = nil
    state.presentedError = nil
    return .loadPuzzle(requestID: state.requestID)
  }

  private func finishGame(
    into state: inout WordGameState,
    puzzle: WordPuzzle,
    won: Bool
  ) {
    state.phase = won ? .won : .lost
    state.route = .result(
      GameResult(
        puzzleID: puzzle.id,
        answer: puzzle.answer,
        won: won,
        attempts: state.evaluations.count,
        maximumAttempts: puzzle.maximumAttempts
      )
    )
  }

  private func normalizedLetter(_ value: String) -> Character? {
    let normalized = value.uppercased()
    guard normalized.count == 1,
      let scalar = normalized.unicodeScalars.first,
      normalized.unicodeScalars.count == 1,
      scalar.value >= 65,
      scalar.value <= 90
    else {
      return nil
    }

    return Character(normalized)
  }
}
