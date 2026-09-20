enum TimerAction { case setTime(Int); case reset }

// Must fail in Dafny: preserving the case payload makes setTime(5) return 5.
//@ verify
//@ ensures \result == 0
func wrongDuration(_ action: TimerAction) -> Int {
  switch action {
  case .setTime(let time): return time
  case .reset: return 0
  }
}
