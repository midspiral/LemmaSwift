import Core
import SwiftUI
import UI

@main
@MainActor
struct LemmaSwiftApp: App {
  @StateObject private var store: AppStore

  init() {
    _store = StateObject(wrappedValue: AppComposition.makeStore())
  }

  var body: some Scene {
    WindowGroup {
      RootView(store: store)
    }
  }
}
