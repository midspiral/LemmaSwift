//@ verify
func badByteOverflow(_ a: UInt8, _ b: UInt8) -> UInt8 {
  a + b
}
