//@ verify
//@ pure
//@ ensures \result >= 0 && \result < 32
func base32Index(_ buffer: UInt32, _ shift: UInt32) -> Int {
  if shift >= 32 { return 0 }
  return Int((buffer >> shift) & 0x1f)
}

//@ verify
//@ pure
//@ ensures \result >= 0 && \result <= 127
func lowSevenBits(_ byte: UInt8) -> Int {
  return Int(byte & 0x7F)
}

//@ verify
//@ requires 0 <= current && current <= 0xFFFFFF
//@ ensures \result >= 0 && \result <= 0xFFFF_FFFF
func appendBigEndianByte(_ current: Int, _ byte: UInt8) -> Int {
  return (current << 8) | Int(byte)
}

//@ verify
//@ ensures \result >= 1 && \result <= 5
func varintByteLength(_ value: UInt32) -> Int {
  var v = value
  var count = 1
  //@ invariant count >= 1 && count <= 5
  //@ invariant count == 1 ==> v <= 0xFFFF_FFFF
  //@ invariant count == 2 ==> v <= 0x01FF_FFFF
  //@ invariant count == 3 ==> v <= 0x0003_FFFF
  //@ invariant count == 4 ==> v <= 0x0000_07FF
  //@ invariant count == 5 ==> v <= 0x0000_000F
  //@ decreases Int(v)
  while v >= 0x80 {
    v >>= 7
    count += 1
  }
  return count
}
