enum TwoBit {
  case a, b, c, d

  //@ verify
  //@ pure
  //@ ensures (raw >> 6 == 0) == (\result == .a)
  init(topByte raw: UInt8) {
    switch raw >> 6 {
    case 0: self = .a
    case 1: self = .b
    case 2: self = .c
    case 3: self = .d
    default: fatalError("Unreachable")
    }
  }
}
