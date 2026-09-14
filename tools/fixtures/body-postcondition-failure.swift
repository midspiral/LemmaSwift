//@ verify
func bodyPostconditionFailure(_ value: Int) -> Int {
  //@ ensures false
  return value
}
