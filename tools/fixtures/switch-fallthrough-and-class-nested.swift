class RecordOwner {}

extension RecordOwner {
  enum Status: Int {
    case idle = 0
    case active = 1
    case done = 2
  }
}

final class StatelessTransitionManager {
  enum Decision: Equatable {
    case allow
    case deny
  }

  init() {}

  //@ verify
  //@ ensures from == to ==> \result == .deny
  //@ ensures from == .done ==> \result == .deny
  func transition(from: RecordOwner.Status, to: RecordOwner.Status) -> Decision {
    switch from {
    case .idle:
      switch to {
      case .idle: return .deny
      case .active:
        fallthrough
      case .done:
        return .allow
      }
    case .active:
      switch to {
      case .done: return .allow
      case .idle, .active: return .deny
      }
    case .done:
      return .deny
    }
  }
}
