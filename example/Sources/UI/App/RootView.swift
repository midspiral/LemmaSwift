import Core
import SwiftUI

public struct RootView: View {
  @ObservedObject private var store: AppStore

  public init(store: AppStore) {
    self.store = store
  }

  public var body: some View {
    NavigationStack {
      switch store.state.route {
      case .wordGame:
        WordGameScreen(
          state: store.state.wordGame,
          send: { action in
            store.send(.wordGame(action))
          }
        )
      }
    }
    .tint(GamePalette.accent)
    .task {
      store.send(.started)
    }
  }
}
