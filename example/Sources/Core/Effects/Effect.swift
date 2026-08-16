public typealias EffectOperation<Effect, Action> = @Sendable (Effect) async -> Action?
