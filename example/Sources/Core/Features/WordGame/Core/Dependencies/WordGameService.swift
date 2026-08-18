public protocol WordGameService: Sendable {
  //@ extern
  //@ contract Loads a normalized five-letter puzzle with a positive attempt limit.
  //@ ensures WordRules.normalizedWord(\result.answer) !== undefined
  //@ ensures \result.maximumAttempts > 0
  func loadPuzzle() async throws(WordGameError) -> WordPuzzle

  //@ extern
  //@ contract Reports whether a normalized word belongs to the service's accepted dictionary.
  //@ requires WordRules.normalizedWord(word) !== undefined
  func isAllowed(_ word: String) async throws(WordGameError) -> Bool
}
