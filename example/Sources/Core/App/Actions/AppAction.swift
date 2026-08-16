public enum AppAction: Equatable, Sendable {
  case started
  case routeChanged(AppRoute)
  case wordGame(WordGameAction)
}
