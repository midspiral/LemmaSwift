// String equality needs a separate Swift/Dafny model and must fail translation.
//@ verify
//@ pure
//@ ensures \result == value
func stringIdentity(_ value: String) -> String {
  return value
}
