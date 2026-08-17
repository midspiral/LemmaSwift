import Core

@MainActor
enum AppComposition {
  static func makeStore() -> AppStore {
    let dependencies = AppDependencies(
      wordGameService: LocalWordGameService()
    )
    let reducer = AppReducer()
    let effectHandler = AppEffectHandler(dependencies: dependencies)

    return AppStore(
      initialState: AppState(),
      reducer: { state, action in
        reducer.reduce(into: &state, action: action)
      },
      effectOperation: { effect in
        await effectHandler.handle(effect)
      }
    )
  }
}
