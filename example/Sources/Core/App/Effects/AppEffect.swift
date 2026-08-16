public enum AppEffect: Equatable, Sendable {
  case wordGame(WordGameEffect)
}

public struct AppEffectHandler: Sendable {
  private let wordGameHandler: WordGameEffectHandler

  public init(dependencies: AppDependencies) {
    wordGameHandler = WordGameEffectHandler(service: dependencies.wordGameService)
  }

  public func handle(_ effect: AppEffect) async -> AppAction? {
    switch effect {
    case .wordGame(let effect):
      guard let action = await wordGameHandler.handle(effect) else {
        return nil
      }

      return .wordGame(action)
    }
  }
}
