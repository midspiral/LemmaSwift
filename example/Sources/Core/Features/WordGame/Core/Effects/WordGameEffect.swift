public enum WordGameEffect: Equatable, Sendable {
  case loadPuzzle(requestID: Int)
  case validateGuess(requestID: Int, guess: String)
}

public struct WordGameEffectHandler: Sendable {
  private let service: any WordGameService

  public init(service: any WordGameService) {
    self.service = service
  }

  public func handle(_ effect: WordGameEffect) async -> WordGameAction? {
    switch effect {
    case .loadPuzzle(let requestID):
      do {
        let puzzle = try await service.loadPuzzle()
        return .puzzleLoaded(requestID: requestID, puzzle: puzzle)
      } catch {
        return .puzzleLoadFailed(requestID: requestID, error: error)
      }

    case .validateGuess(let requestID, let guess):
      do {
        guard try await service.isAllowed(guess) else {
          return .guessValidationFailed(
            requestID: requestID,
            error: .notInWordList
          )
        }

        return .guessValidated(requestID: requestID, guess: guess)
      } catch {
        return .guessValidationFailed(requestID: requestID, error: error)
      }
    }
  }
}
