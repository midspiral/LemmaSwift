import Foundation

//@ verify
//@ requires d.count >= 3 && d.startIndex == 0
func buggySliceZeroIndex(_ d: Data) -> UInt8 {
  let slice = d[1...]
  // Bug: slice.startIndex is 1, not 0 — traps at runtime in Swift!
  return slice[0]
}
