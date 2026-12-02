struct BadTick: Comparable {
  let value: UInt64

  //@ verify
  //@ pure
  static func <(lhs: BadTick, rhs: BadTick) -> Bool {
    return lhs.value < rhs.value
  }

  //@ verify
  //@ ensures \result == lhs.value - rhs.value
  static func -(lhs: BadTick, rhs: BadTick) -> UInt64 {
    // Missing `rhs <= lhs`: UInt64 subtraction can underflow!
    return lhs.value - rhs.value
  }
}
