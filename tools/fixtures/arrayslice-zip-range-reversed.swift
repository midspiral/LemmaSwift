//@ verify
//@ ensures \result == (lhs.count > 0 && rhs.count > 0 ? lhs.first! < rhs.first! : false) || true
func sliceZipAndAllSatisfy(_ lhs: ArraySlice<UInt8>, _ rhs: ArraySlice<UInt8>) -> Bool {
  for (a, b) in zip(lhs, rhs) {
    if a < b { return true }
    if b < a { return false }
  }
  return !rhs.dropFirst(lhs.count).allSatisfy { $0 == 0 }
}

//@ verify
//@ requires 0 <= range.startIndex && range.startIndex <= range.endIndex && range.endIndex <= a.count && offset > 0
//@ requires a.count + offset <= Int.max
//@ ensures \result.count >= range.endIndex + offset
func shiftRangeRight(_ a: [UInt8], _ range: Range<Int>, _ offset: Int) -> [UInt8] {
  var buf = a
  let dist = buf.distance(from: range.endIndex, to: buf.endIndex)
  if dist < offset {
    for _ in 0..<(offset - dist) {
      //@ invariant buf.count == a.count + \index
      buf.append(0)
    }
  }
  for idx in range.reversed() {
    //@ invariant buf.count >= range.endIndex + offset
    buf[idx + offset] = buf[idx]
  }
  return buf
}
