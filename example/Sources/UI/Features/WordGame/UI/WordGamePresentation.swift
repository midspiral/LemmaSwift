import Core

extension WordGameError {
  var title: String {
    switch self {
    case .unavailable:
      return "Game unavailable"
    case .invalidPuzzle, .unexpected:
      return "Something went wrong"
    case .incompleteGuess, .invalidCharacters, .notInWordList:
      return "Try another word"
    }
  }

  var message: String {
    switch self {
    case .unavailable:
      return "A new puzzle could not be loaded right now."
    case .invalidPuzzle:
      return "The word source returned a puzzle the game cannot use."
    case .incompleteGuess(let requiredLength):
      return "Enter exactly \(requiredLength) letters before submitting."
    case .invalidCharacters:
      return "Guesses can contain letters A through Z only."
    case .notInWordList:
      return "That guess is not in the local word list."
    case .unexpected:
      return "The game hit an unexpected problem. Please try again."
    }
  }
}

extension LetterMark {
  var accessibilityName: String {
    switch self {
    case .absent:
      return "not in the word"
    case .present:
      return "in the word, wrong position"
    case .correct:
      return "correct position"
    }
  }
}
