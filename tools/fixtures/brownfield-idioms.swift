enum AppLog {
  //@ extern
  static func warn(_ message: @autoclosure () -> String, file: String = #fileID, line: Int = #line) {}
}

//@ extern
//@ requires condition
func appPrecondition(_ condition: Bool, _ message: @autoclosure () -> String = "", line: Int = #line) {}

class TimestampHelper {
  //@ verify
  //@ requires oldRange == nil || oldRange!.upperBound < UInt64.max
  //@ ensures \result.lowerBound <= \result.upperBound
  static func nextRange(_ oldRange: ClosedRange<UInt64>?, _ proposed: UInt64) -> ClosedRange<UInt64> {
    if let oldRange, oldRange.contains(proposed) {
      return oldRange.lowerBound...(oldRange.upperBound + 1)
    }
    return proposed...proposed
  }
}

enum AlphabetEncoder {
  private static let table = Array("0123456789ABCDEF")

  //@ verify
  //@ requires n >= 0 && n < 16
  //@ ensures \result.count == 2
  static func twoHexChars(_ n: Int) -> String {
    var out = ""
    out.append(table[n])
    out.append(table[15 - n])
    return out
  }
}

//@ verify
//@ requires n >= 0 && n < 1000
//@ ensures (\result + n + 2) % 80 == 0
//@ ensures \result >= 0 && \result < 80
func paddingAmount(_ n: Int) -> Int {
  appPrecondition(n >= 0, "n must be nonnegative")
  let pad: Int = {
    let withTerm = n + 2
    var parts = withTerm / 80
    if !withTerm.isMultiple(of: 80) {
      parts += 1
    }
    return parts * 80 - 2 - n
  }()
  AppLog.warn("computed pad = \(pad)")
  return pad
}

//@ verify
//@ ensures \result >= 1 && \result < 0x1000000
func randomPreKey() -> UInt32 {
  return UInt32.random(in: 1..<0x1000000)
}
