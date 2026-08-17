public enum WordGameAction: Equatable, Sendable {
  case appeared
  case retryTapped
  case newGameTapped
  case puzzleLoaded(requestID: Int, puzzle: WordPuzzle)
  case puzzleLoadFailed(requestID: Int, error: WordGameError)
  case letterTapped(String)
  case deleteTapped
  case submitTapped
  case guessValidated(requestID: Int, guess: String)
  case guessValidationFailed(requestID: Int, error: WordGameError)
  case helpTapped
  case routeDismissed
  case errorDismissed
}
