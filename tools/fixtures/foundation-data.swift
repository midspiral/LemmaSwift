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
//@ requires env.payload.count < 1000
//@ ensures \result.count == env.payload.count + 2
func padEnvelope(_ env: DataEnvelope) -> Data {
  return env.payload.appendDelimAndZero()
}
