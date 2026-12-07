enum TwoBitFail {
  case a, b

  //@ verify
  //@ pure
  init(topByte raw: UInt8) {
    switch raw >> 6 {
    case 0: self = .a
    case 1: self = .b
    default: fatalError("Reachable for 2 and 3")
    }
  }
}
