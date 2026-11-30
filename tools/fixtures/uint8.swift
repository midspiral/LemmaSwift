//@ verify
//@ pure
//@ requires 0 <= n && n <= 65535
//@ ensures \result.count == 2
//@ ensures Int(\result[0]) * 256 + Int(\result[1]) == n
func encodeUInt16BE(_ n: Int) -> [UInt8] {
  let hi: UInt8 = UInt8(n / 256)
  let lo: UInt8 = UInt8(n % 256)
  return [hi, lo]
}

//@ verify
//@ pure
//@ requires bytes.count >= 2
//@ ensures 0 <= \result && \result <= 65535
func decodeUInt16BE(_ bytes: [UInt8]) -> Int {
  Int(bytes[0]) * 256 + Int(bytes[1])
}

//@ verify
//@ pure
//@ requires a <= 100 && b <= 100
//@ ensures \result == a + b
func addSmallBytes(_ a: UInt8, _ b: UInt8) -> UInt8 {
  a + b
}

//@ verify
//@ pure
//@ ensures \result == (b == 0x4C || b == 0b0101_0011)
func isMagicByte(_ b: UInt8) -> Bool {
  b == 0x4C || b == 0b0101_0011
}

//@ verify
//@ ensures \result == (Int(a) + Int(b)) % 256
func wrappingAddMod256(_ a: UInt8, _ b: UInt8) -> UInt8 {
  let sum = Int(a) + Int(b)
  return UInt8(sum % 256)
}

//@ verify
//@ requires xs.count <= 1000
//@ ensures 0 <= Int(\result) && Int(\result) <= 255
func checksumMod256(_ xs: [UInt8]) -> UInt8 {
  var acc = 0
  var i = 0
  //@ invariant 0 <= i && i <= xs.count
  //@ invariant 0 <= acc && acc < 256
  //@ decreases xs.count - i
  while i < xs.count {
    acc = (acc + Int(xs[i])) % 256
    i += 1
  }
  return UInt8(acc)
}
