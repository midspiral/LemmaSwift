import Foundation

enum FrameError: Error, Equatable {
  case empty
}

extension Data {
  //@ verify
  //@ requires self.startIndex <= 1_000_000_000 && self.count < 1000
  //@ ensures \result.count == self.count + 2
  //@ ensures \result.startIndex == self.startIndex
  //@ ensures \result[..<(self.startIndex + self.count)] == self
  //@ ensures \result[self.startIndex + self.count] == 0x80 && \result[self.startIndex + self.count + 1] == 0x00
  func appendDelimAndZero() -> Data {
    return self + [0x80] + Data(count: 1)
  }

  //@ verify
  //@ requires self.startIndex <= 1_000_000_000 && self.count < 1000
  //@ ensures \result == self
  func stripTrailingZerosAfterDelim() -> Data {
    let padded = self.appendDelimAndZero()
    guard let idx = padded.lastIndex(where: { $0 != 0 }), padded[idx] == 0x80 else {
      return padded
    }
    return padded[..<idx]
  }

  //@ verify
  //@ ensures \old(self).isEmpty ==> (\result == .failure(.empty) && self == \old(self) && self.startIndex == \old(self).startIndex)
  //@ ensures !\old(self).isEmpty ==> (\result == .success(\old(self)[\old(self).startIndex]) && self.count == \old(self).count - 1 && self.startIndex == \old(self).startIndex + 1)
  mutating func popFirstByte() throws(FrameError) -> UInt8 {
    if self.isEmpty {
      throw .empty
    }
    return self.removeFirst()
  }
}

//@ verify
//@ requires d.count >= 2 && d.startIndex == 0
//@ ensures \result == d[1]
func readSecondByteSafely(_ d: Data) -> UInt8 {
  let slice = d[1...]
  return slice[slice.startIndex]
}

//@ verify
//@ requires d.count >= 1
//@ ensures \result == .success(d[d.startIndex])
func popUsingTry(_ d: Data) throws(FrameError) -> UInt8 {
  var copy = d
  return try copy.popFirstByte()
}

extension Data {
  enum SliceError: Error, Equatable {
    case missing
  }
}

struct DataEnvelope {
  let payload: Data
}

//@ verify
//@ ensures switch \result { case .failure(let e): input == nil && e == .missing case .success(let env): input != nil && env.payload.count == input!.count }
func wrapOptionalData(_ input: Data?) throws(Data.SliceError) -> DataEnvelope {
  guard let raw = input else {
    throw .missing
  }
  return DataEnvelope(payload: raw)
}

//@ verify
//@ requires env.payload.startIndex <= 1_000_000_000 && env.payload.count < 1000
//@ ensures \result.count == env.payload.count + 2
func padEnvelope(_ env: DataEnvelope) -> Data {
  return env.payload.appendDelimAndZero()
}

//@ verify
//@ requires d.count >= 2
//@ ensures \result.count == d.count - 2
//@ ensures \result.startIndex == d.startIndex + 2
func dropFirstSliceOffset(_ d: Data) -> Data {
  return d.dropFirst(2)
}

//@ verify
//@ requires d.count >= 1 && d.count <= 16
//@ ensures \result.count == d.count
func rangeSliceBeforeLoop(_ d: Data) -> Data {
  let range: Range<Int> = d.startIndex..<(d.startIndex + d.count)
  let opened = d[range]
  var out = Data()
  var i = 0
  while i < opened.count {
    //@ invariant 0 <= i && i <= opened.count
    //@ invariant out.startIndex == 0
    //@ invariant out.count == i
    //@ decreases opened.count - i
    out.append(opened[opened.startIndex + i])
    i += 1
  }
  return out
}

//@ verify
//@ requires n >= 0 && n <= 16
//@ ensures \result == n
func siblingBranchLocalLoops(_ flag: Bool, _ n: Int) -> Int {
  var total = 0
  if flag {
    var end = 0
    while end < n {
      //@ invariant 0 <= end && end <= n
      //@ invariant total == end
      //@ decreases n - end
      total += 1
      end += 1
    }
  } else {
    var end = 0
    while end < n {
      //@ invariant 0 <= end && end <= n
      //@ invariant total == end
      //@ decreases n - end
      total += 1
      end += 1
    }
  }
  return total
}

//@ verify
//@ ensures d.isEmpty ==> \result == nil
//@ ensures !d.isEmpty ==> \result == d[d.startIndex]
func dataFirstByte(_ d: Data) -> UInt8? {
  return d.first
}

//@ verify
//@ requires d.count >= 2 && d.count <= 32
//@ ensures \result.count == d.count + 4
//@ ensures \result[0] == d[d.startIndex]
func dataCapacityAndBytes(_ d: Data) -> [UInt8] {
  var buf = Data(capacity: d.count + 4)
  let bytes = [UInt8](d)
  let pad = [UInt8](repeating: 0, count: 4)
  buf.append(contentsOf: bytes)
  buf.append(contentsOf: pad)
  return [UInt8](buf)
}

//@ verify
//@ requires n >= 0 && n <= 1_000_000
//@ ensures \result >= n && \result <= n + 3
//@ ensures \result % 4 == 0
func alignUp4(_ n: Int) -> Int {
  return (n + 3) & ~3
}

//@ verify
//@ ensures \result == 255 - x
func invertByte(_ x: UInt8) -> UInt8 {
  return ~x
}

//@ verify
//@ ensures \result == (lhs == rhs)
func ctEq(_ lhs: Data, _ rhs: Data) -> Bool {
  guard lhs.count == rhs.count else { return false }
  var diff: UInt8 = 0
  for (l, r) in zip(lhs, rhs) {
    //@ invariant (diff == 0) <==> forall(k: int, 0 <= k && k < \index ==> lhs[lhs.startIndex + k] == rhs[rhs.startIndex + k])
    diff |= l ^ r
  }
  return diff == 0
}

//@ verify
//@ requires d.startIndex == 0 && d.count <= 100
//@ ensures \result.count == d.count + 1
func insertLeadingZero(_ d: Data) -> Data {
  var copy = d
  copy.insert(0x00, at: 0)
  return copy
}

//@ verify
//@ ensures \result.count <= xs.count
//@ ensures xs.count >= 1 ==> \result.count >= 1
func stripLeadingZerosSlice(_ xs: [UInt8]) -> ArraySlice<UInt8> {
  var s = xs[...]
  while s.count > 1, s.first == 0x00 {
    //@ invariant s.count <= xs.count && (xs.count >= 1 ==> s.count >= 1)
    //@ decreases s.count
    s = s.dropFirst()
  }
  return s
}

//@ verify
//@ ensures \result == 6
func rangeReduceSum() -> Int {
  (0..<4).reduce(0) { $0 + $1 }
}
