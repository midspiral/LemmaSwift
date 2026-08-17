public struct AppState: Equatable, Sendable {
  public internal(set) var route: AppRoute
  public internal(set) var wordGame: WordGameState

  internal var hasStarted = false

  public init(
    route: AppRoute = .wordGame,
    wordGame: WordGameState = WordGameState()
  ) {
    self.route = route
    self.wordGame = wordGame
  }
}

public typealias AppStore = Store<AppState, AppAction, AppEffect>
