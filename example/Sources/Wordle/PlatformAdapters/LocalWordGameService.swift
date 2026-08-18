import Core
import Foundation

// Serves puzzles and validates guesses entirely from the bundled word list, so the game
// works offline and deterministically. Avoids repeating the previous answer back-to-back,
// which is the one repetition a player notices immediately.
actor LocalWordGameService: WordGameService {
  private var previousAnswer: String?

  func loadPuzzle() async throws(WordGameError) -> WordPuzzle {
    let candidates = WordList.answers.filter { $0 != previousAnswer }
    guard let answer = (candidates.isEmpty ? WordList.answers : candidates).randomElement() else {
      throw .unavailable
    }

    previousAnswer = answer
    return try WordPuzzle(answer: answer)
  }

  func isAllowed(_ word: String) async throws(WordGameError) -> Bool {
    guard let normalizedWord = WordRules.normalizedWord(word) else {
      throw .invalidCharacters
    }

    return WordList.acceptedGuesses.contains(normalizedWord)
  }
}
