// A String-backed raw enum under the unicodeNFC profile: the synthesized initializer compares
// raw values the way Swift does, by canonical equivalence, so either spelling of an accent
// reconstructs the case.

public enum Accent: String, Equatable, Sendable {
  case cafe = "caf\u{E9}"
  case naive = "na\u{EF}ve"
}

//@ pure
//@ verify
//@ ensures \result == Accent.cafe
public func decomposedSpelling() -> Accent? {
  return Accent(rawValue: "cafe\u{301}")
}
