import Foundation

enum LookupTable {
  static let lengths: [String: Int] = [
    "DE": 22,
    "FR": 27,
    "GB": 22,
  ]

  //@ verify
  //@ ensures country == "DE" ==> \result == 22
  //@ ensures country == "XX" ==> \result == nil
  static func expectedLength(_ country: String) -> Int? {
    lengths[country]
  }
}

//@ verify
//@ ensures \result == 255
func parseHexFF() -> UInt8? {
  UInt8("ff", radix: 16)
}

//@ verify
//@ ensures \result == nil
func parseHexOverflow() -> UInt8? {
  UInt8("100", radix: 16)
}

//@ verify
//@ ensures \result == 35
func parseBase36Z() -> Int? {
  Int("z", radix: 36)
}

//@ verify
//@ ensures \result == -26
func parseSignedHex() -> Int? {
  Int("-1A", radix: 16)
}

//@ verify
//@ ensures \result == "AB1Z"
func upperExample() -> String {
  "ab1z".uppercased()
}

//@ verify
//@ ensures \result.count == s.count
func upperPreservesLength(_ s: String) -> String {
  s.uppercased()
}

//@ verify
//@ ensures \result == "BC"
func stringIndexSlice() -> String {
  let s = "ABCD"
  let sub = s[...]
  let i1 = sub.index(sub.startIndex, offsetBy: 1)
  let i3 = sub.index(i1, offsetBy: 2)
  return String(sub[i1..<i3])
}

//@ verify
//@ ensures \result.0 == "AB" && \result.1 == "CD"
func stringIndexSplit() -> (String, String) {
  let sub = "ABCD"[...]
  let mid = sub.index(sub.startIndex, offsetBy: 2)
  return (String(sub[..<mid]), String(sub[mid...]))
}

//@ verify
//@ ensures \result == true
func stringFirstChar() -> Bool {
  let s = "+12"
  return s.first! == "+"
}

//@ verify
//@ ensures \result.count == 2 && \result[0] == 10 && \result[1] == 35
func compactMapBase36() -> [Int] {
  let s = "az"
  return s.uppercased().compactMap { ch in
    Int(String(ch), radix: 36)
  }
}

//@ verify
//@ ensures \result == true || \result == false
func reduceMultiStmt(_ xs: [Int], _ target: Int) -> Bool {
  let found = xs.reduce(false) { acc, x in
    let matches = x == target
    return acc || matches
  }
  return found
}

enum FieldCheck: Equatable {
  case valid
  case pending
  case bad(Int)
}

//@ verify
//@ ensures x < 0 ==> \result == (focused ? .pending : .bad(1))
//@ ensures x > 10 ==> \result == .bad(2)
//@ ensures 0 <= x && x <= 10 ==> \result == .valid
func localHelperCheck(_ x: Int, _ focused: Bool) -> FieldCheck {
  func maybePending(_ code: Int, _ isFocused: Bool) -> FieldCheck {
    if isFocused {
      return .pending
    }
    return .bad(code)
  }
  if x < 0 {
    return maybePending(1, focused)
  }
  if x > 10 {
    return .bad(2)
  }
  return .valid
}

extension Data {
  //@ verify
  //@ ensures hex.count != 2 ==> \result == nil
  //@ ensures \result != nil ==> \result!.count == 1
  init?(singleHexByte hex: String) {
    guard hex.count == 2 else { return nil }
    var bytes: [UInt8] = []
    bytes.reserveCapacity(hex.count / 2)
    let slice = hex[...]
    if slice.first! == "+" || slice.first! == "-" {
      return nil
    }
    let end = slice.index(slice.startIndex, offsetBy: 2)
    guard let byte = UInt8(slice[..<end], radix: 16) else {
      return nil
    }
    bytes.append(byte)
    self.init(bytes)
  }

  //@ verify
  //@ ensures hex.count != 2 ==> \result == nil
  //@ ensures \result != nil ==> \result!.count == 1
  static func fromSingleHexByte(_ hex: String) -> Data? {
    Data(singleHexByte: hex)
  }
}

//@ verify
//@ pure
//@ ensures \result == x
func bitPatternRoundTrip64(_ x: Int64) -> Int64 {
  return Int64(bitPattern: UInt64(bitPattern: x))
}

//@ verify
//@ pure
//@ ensures x >= 0 ==> \result == UInt64(x)
//@ ensures x < 0 ==> \result > UInt64(Int64.max)
func bitPatternSign64(_ x: Int64) -> UInt64 {
  return UInt64(bitPattern: x)
}

//@ verify
//@ pure
//@ ensures \result == x
func bitPatternRoundTrip32(_ x: Int32) -> Int32 {
  return Int32(bitPattern: UInt32(bitPattern: x))
}

struct AliasMapBox {
  typealias ValueAlias = UInt64
  typealias MapAlias = [Int: ValueAlias]
  var items = MapAlias()

  //@ verify
  //@ ensures \result.items.isEmpty
  init() {}

  //@ verify
  //@ ensures \result.items == initial
  init(initial: MapAlias = MapAlias()) {
    self.items = initial
  }

  //@ verify
  //@ requires items.count < Int.max
  //@ ensures self.items[key] == value
  mutating func setOptional(_ key: Int, _ value: ValueAlias?) {
    items[key] = value
  }
}

struct TagValue: Equatable {
  let code: Int

  //@ verify
  //@ pure
  //@ ensures \result == TagValue(code: 0)
  static var empty: TagValue { TagValue(code: 0) }
}

//@ verify
//@ pure
//@ ensures \result == (t.code == 0)
func isTagEmpty(_ t: TagValue) -> Bool {
  return t == .empty
}

//@ verify
//@ pure
//@ requires a.count + b.count <= Int.max
//@ ensures a < b ==> \result == a + b
//@ ensures !(a < b) ==> \result == b + a
func asciiOrderedConcat(_ a: String, _ b: String) -> String {
  if a < b {
    return a + b
  }
  return b + a
}

//@ verify
//@ pure
//@ ensures \result == (a <= b && b >= a)
func asciiLeqMirror(_ a: String, _ b: String) -> Bool {
  return a <= b && b >= a
}
