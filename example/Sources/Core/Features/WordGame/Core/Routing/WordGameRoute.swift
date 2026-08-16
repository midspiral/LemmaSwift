public enum WordGameRoute: Equatable, Sendable, Identifiable {
  case help
  case result(GameResult)

  public var id: String {
    switch self {
    case .help:
      return "help"
    case .result(let result):
      return "result-\(result.puzzleID.uuidString)"
    }
  }
}
