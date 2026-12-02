enum Limits {
  static let maxId: UInt32 = 0x1000000
  static let blockSize: UInt64 = 16
}

//@ verify
//@ pure
//@ requires lastId < Limits.maxId
//@ ensures \result >= 1 && \result < Limits.maxId
func nextId(_ lastId: UInt32) -> UInt32 {
  if lastId + 1 < Limits.maxId {
    return lastId + 1
  }
  return 1
}

//@ verify
//@ ensures \result == nil <==> (a + b > UInt64.max)
//@ ensures \result != nil ==> \result! == a + b
func checkedAdd64(_ a: UInt64, _ b: UInt64) -> UInt64? {
  let (sum, overflow) = a.addingReportingOverflow(b)
  if overflow { return nil }
  return sum
}

//@ verify
//@ ensures \result == nil <==> (x > UInt16.max)
//@ ensures \result != nil ==> Int(\result!) == Int(x)
func narrowToUInt16(_ x: UInt64) -> UInt16? {
  return UInt16(exactly: x)
}

//@ verify
//@ requires oldRange == nil || oldRange!.upperBound < UInt64.max
//@ ensures \result.lowerBound <= \result.upperBound
//@ ensures oldRange != nil && oldRange!.contains(proposed) ==> (\result.lowerBound == oldRange!.lowerBound && \result.upperBound == oldRange!.upperBound + 1)
//@ ensures (oldRange == nil || !oldRange!.contains(proposed)) ==> (\result.lowerBound == proposed && \result.upperBound == proposed)
func extendTimestampRange(_ oldRange: ClosedRange<UInt64>?, _ proposed: UInt64) -> ClosedRange<UInt64> {
  if let oldRange, oldRange.contains(proposed) {
    return oldRange.lowerBound...(oldRange.upperBound + 1)
  }
  return proposed...proposed
}

//@ verify
//@ requires 0 <= start && start <= end && end < 1000
//@ ensures \result.lowerBound == start && \result.upperBound == end
//@ ensures \result.contains(x) == (start <= x && x < end)
func makeSpan(_ start: Int, _ end: Int, _ x: Int) -> Range<Int> {
  return start..<end
}
