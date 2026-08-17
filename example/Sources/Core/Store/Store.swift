import Combine

@MainActor
public final class Store<State, Action: Sendable, Effect: Sendable>: ObservableObject {
  @Published public private(set) var state: State

  private let reducer: (inout State, Action) -> Effect?
  private let effectOperation: EffectOperation<Effect, Action>

  public init(
    initialState: State,
    reducer: @escaping (inout State, Action) -> Effect?,
    effectOperation: @escaping EffectOperation<Effect, Action>
  ) {
    state = initialState
    self.reducer = reducer
    self.effectOperation = effectOperation
  }

  public func send(_ action: Action) {
    guard let effect = reducer(&state, action) else {
      return
    }

    let effectOperation = effectOperation
    Task { [weak self] in
      guard let response = await effectOperation(effect) else {
        return
      }

      self?.send(response)
    }
  }
}
