//@ verify
func emptyRandom(_ lo: UInt32, _ hi: UInt32) -> UInt32 {
  if lo <= hi {
    return UInt32.random(in: lo..<hi)
  }
  return 0
}
