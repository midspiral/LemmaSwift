import Foundation

enum FrameError: Error, Equatable {
  case empty
}

extension Data {
  //@ verify
  //@ requires self.count < 1000
  //@ ensures \result.count == self.count + 2
  //@ ensures \result.startIndex == 0
  //@ ensures \result[..<self.count] == self
  //@ ensures \result[self.count] == 0x80 && \result[self.count + 1] == 0x00
  func appendDelimAndZero() -> Data {
    return self + [0x80] + Data(count: 1)
  }

  //@ verify
  //@ requires self.count < 1000
  //@ ensures \result == self
  func stripTrailingZerosAfterDelim() -> Data {
    let padded = self.appendDelimAndZero()
    guard let idx = padded.lastIndex(where: { $0 != 0 }), padded[idx] == 0x80 else {
      return padded
    }
    return padded[..<idx]
  }

  //@ verify
  //@ ensures \old(self).isEmpty ==> (\result == .failure(.empty) && self == \old(self))
  //@ ensures !\old(self).isEmpty ==> (\result == .success(\old(self)[\old(self).startIndex]) && self.count == \old(self).count - 1)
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
