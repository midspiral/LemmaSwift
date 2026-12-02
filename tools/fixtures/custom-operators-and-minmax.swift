struct Tick: Comparable {
  let value: UInt64

  //@ verify
  //@ pure
  //@ ensures \result == (lhs.value < rhs.value)
  static func <(lhs: Tick, rhs: Tick) -> Bool {
    return lhs.value < rhs.value
  }

  //@ verify
  //@ requires rhs <= lhs
  //@ ensures \result == lhs.value - rhs.value
  static func -(lhs: Tick, rhs: Tick) -> UInt64 {
    return lhs.value - rhs.value
  }
}

enum Level: UInt, Comparable {
  case low = 1
  case mid = 2
  case high = 3

  //@ verify
  //@ pure
  //@ ensures \result == (lhs.rawValue < rhs.rawValue)
  static func <(lhs: Level, rhs: Level) -> Bool {
    return lhs.rawValue < rhs.rawValue
  }
}

//@ verify
//@ ensures \result <= a && \result <= b
//@ ensures \result == a || \result == b
func clampLevel(_ a: Level, _ b: Level = .high) -> Level {
  return min(a, b)
}

//@ verify
//@ ensures \result >= a && \result >= b
//@ ensures \result == a || \result == b
func raiseInt(_ a: Int, _ b: Int) -> Int {
  return max(a, b)
}

//@ verify
//@ requires a <= b
//@ ensures \result == b.value - a.value
//@ ensures !(b < a)
func elapsed(_ a: Tick, _ b: Tick) -> UInt64 {
  return b - a
}
