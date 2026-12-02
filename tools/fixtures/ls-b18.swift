enum FieldStatus<Err> {
  case potentiallyValid
  case fullyValid
  case invalid(Err)
}

typealias PlainStatus = FieldStatus<Void>

extension FieldStatus where Err == Void {
  //@ verify
  //@ pure
  //@ ensures switch (self, other) { case (.invalid, _), (_, .invalid): switch \result { case .invalid: true; default: false }; case (.potentiallyValid, _), (_, .potentiallyValid): switch \result { case .potentiallyValid: true; default: false }; default: switch \result { case .fullyValid: true; default: false } }
  func combine(with other: Self) -> Self {
    switch (self, other) {
    case (.invalid, _), (_, .invalid):
      return .invalid(())
    case (.potentiallyValid, _), (_, .potentiallyValid):
      return .potentiallyValid
    default:
      return .fullyValid
    }
  }
}

//@ verify
//@ ensures \result
func combineCommutativeCheck(_ a: PlainStatus, _ b: PlainStatus) -> Bool {
  let lhs = a.combine(with: b)
  let rhs = b.combine(with: a)
  switch (lhs, rhs) {
  case (.invalid, .invalid), (.potentiallyValid, .potentiallyValid), (.fullyValid, .fullyValid):
    return true
  default:
    return false
  }
}

enum LoadMode {
  case sameLocation(Int)
  case older
  case newer
}

//@ verify
//@ ensures switch mode { case .sameLocation(let n): \result == (n == 0); default: !\result }
func isZeroSameLocation(_ mode: LoadMode) -> Bool {
  if case .sameLocation(let n) = mode, n == 0 {
    return true
  }
  return false
}

//@ verify
//@ ensures switch mode { case .older: \result == 1; default: \result == 2 }
func switchTailBreak(_ mode: LoadMode) -> Int {
  var hit = 0
  switch mode {
  case .older: return 1
  default:
    hit = 2
    //@ assert hit == 2
    break
  }
  return hit
}

//@ verify
//@ ensures switch mode { case .older: \result == 1; default: \result == 0 }
func switchTailBreakInsideLoop(_ mode: LoadMode) -> Int {
  while true {
    switch mode {
    case .older: return 1
    default: break
    }
    return 0
  }
}

//@ verify
//@ requires a.count <= 1000 && b.count <= 1000
//@ ensures \result == a.union(b)
func mergeSets(_ a: Set<Int>, _ b: Set<Int>) -> Set<Int> {
  var copy = a
  copy.formUnion(b)
  return copy
}

//@ verify
//@ requires a.count <= 1000 && xs.count <= 1000
//@ ensures \result == a.union(Set(xs))
func mergeSetAndArray(_ a: Set<Int>, _ xs: [Int]) -> Set<Int> {
  var copy = a
  copy.formUnion(xs)
  return copy
}

//@ verify
//@ ensures \result == (s.hasPrefix("34") || s.hasPrefix("37"))
func startsWithAmex(_ s: String) -> Bool {
  s.starts(with: "34") || s.starts(with: "37")
}

//@ verify
//@ requires s.count >= 2
//@ ensures \result.count == 2
//@ ensures s.hasPrefix(\result)
func firstTwoChars(_ s: String) -> String {
  String(s.prefix(2))
}

//@ verify
//@ ensures \result
func parseDecimalEdgeCases() -> Bool {
  let a = Int("0")
  let b = Int("05")
  let c = Int("-7")
  let d = Int("")
  let e = Int("12a")
  let u1 = UInt8("255")
  let u2 = UInt8("256")
  let u3 = UInt8("-1")
  return a == 0 && b == 5 && c == -7 && d == nil && e == nil && u1 == 255 && u2 == nil && u3 == nil
}

extension String {
  //@ verify
  //@ requires self.count <= 1000
  //@ ensures \result >= 0
  func countReversedChars() -> Int {
    var n = 0
    //@ invariant 0 <= n
    for c in reversed() {
      let one = String(c)
      //@ assert one.count == 1
      if n < 1000 {
        n += one.count
      }
    }
    return n
  }
}
