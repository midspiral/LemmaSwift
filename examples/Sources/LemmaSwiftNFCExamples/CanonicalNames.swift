// The unicodeNFC text profile on a user-visible name: equality is canonical equivalence, so a
// decomposed spelling typed on one keyboard equals the composed spelling stored from another.
// This module selects `textProfile = "unicodeNFC"`.

//@ pure
//@ verify
//@ ensures \result == "caf\u{E9}"
public func canonicalCafe() -> String {
  return "cafe\u{301}"
}

//@ pure
//@ verify
//@ requires stored == typed
//@ ensures \result == typed + suffix
public func withSuffix(_ stored: String, _ typed: String, _ suffix: String) -> String {
  return stored + suffix
}
