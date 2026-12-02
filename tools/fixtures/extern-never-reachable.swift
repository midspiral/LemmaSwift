//@ extern
//@ requires false
func appFail(_ message: @autoclosure () -> String = "") -> Never { fatalError() }

//@ verify
func reachableFail(_ x: Int?) -> Int {
  guard let v = x else {
    appFail("missing")
  }
  return v
}
