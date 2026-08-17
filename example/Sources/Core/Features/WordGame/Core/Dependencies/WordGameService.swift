public protocol WordGameService: Sendable {
  // @annotation(
  //   ensuresOnReturn: result.answer.count == WordRules.wordLength,
  //   ensuresOnReturn: result.maximumAttempts > 0
  // )
  func loadPuzzle() async throws(WordGameError) -> WordPuzzle

  // @annotation(
  //   requires: WordRules.normalizedWord(word) != nil,
  //   ensuresOnReturn: result => word belongsTo acceptedDictionary
  // )
  func isAllowed(_ word: String) async throws(WordGameError) -> Bool
}
