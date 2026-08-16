public enum WordGameError: Error, Equatable, Sendable {
  case unavailable
  case invalidPuzzle
  case incompleteGuess(requiredLength: Int)
  case invalidCharacters
  case notInWordList
  case unexpected
}
