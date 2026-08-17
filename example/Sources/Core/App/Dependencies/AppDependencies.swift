public struct AppDependencies: Sendable {
  public let wordGameService: any WordGameService

  public init(wordGameService: any WordGameService) {
    self.wordGameService = wordGameService
  }
}
