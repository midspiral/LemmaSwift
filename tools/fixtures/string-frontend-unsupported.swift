// Text backend models exist, but source String translation is not integrated yet.
//@ verify
//@ pure
//@ ensures \result == value
func stringIdentity(_ value: String) -> String {
  return value
}
