enum Priority: Int {
  case low = 1
  case medium
  case high = 10
}

enum Envelope: Equatable {
  case priority(Priority)
  case custom

  //@ verify
  //@ pure
  //@ ensures \result >= 0
  var code: Int {
    switch self {
    case .priority(let p): return p.rawValue
    case .custom: return 0
    }
  }

  //@ verify
  //@ ensures \result != nil ==> \result!.code == code
  //@ ensures (code == 0 || Priority(rawValue: code) != nil) ==> (\result != nil && \result!.code == code)
  init?(code: Int) {
    if let p = Priority(rawValue: code) {
      self = .priority(p)
    } else if code == 0 {
      self = .custom
    } else {
      return nil
    }
  }
}

//@ verify
//@ ensures \result == p
func priorityRoundTrip(_ p: Priority) -> Priority? {
  return Priority(rawValue: p.rawValue)
}

//@ verify
//@ ensures \result == e
func envelopeRoundTrip(_ e: Envelope) -> Envelope? {
  return Envelope(code: e.code)
}
