public struct AppReducer: Sendable {
  private let wordGameReducer = WordGameReducer()

  public init() {}

  // @annotation(
  //   invariant: WordGameReducer.invariantsHold(state.wordGame),
  //   ensures: action.isWordGameAction => WordGameReducer.invariantsHold(state.wordGame)
  // )
  public func reduce(
    into state: inout AppState,
    action: AppAction
  ) -> AppEffect? {
    switch action {
    case .started:
      guard !state.hasStarted else {
        return nil
      }

      state.hasStarted = true
      state.route = .wordGame
      return reduceWordGame(into: &state, action: .appeared)

    case .routeChanged(let route):
      state.route = route
      return nil

    case .wordGame(let action):
      return reduceWordGame(into: &state, action: action)
    }
  }

  private func reduceWordGame(
    into state: inout AppState,
    action: WordGameAction
  ) -> AppEffect? {
    guard
      let effect = wordGameReducer.reduce(
        into: &state.wordGame,
        action: action
      )
    else {
      return nil
    }

    return .wordGame(effect)
  }
}
