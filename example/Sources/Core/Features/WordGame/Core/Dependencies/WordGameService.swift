public protocol WordGameService: Sendable {
  func loadPuzzle() async throws(WordGameError) -> WordPuzzle
  func isAllowed(_ word: String) async throws(WordGameError) -> Bool
}
