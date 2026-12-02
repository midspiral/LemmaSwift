//@ extern
//@ requires condition
func appPrecondition(_ condition: Bool, _ message: @autoclosure () -> String = "") {}

//@ verify
func failsExternPrecondition(_ x: Int) -> Int {
  appPrecondition(x > 0, "must be positive")
  return x
}
