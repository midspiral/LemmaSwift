enum AppLog {
  //@ extern
  static func warn(_ message: @autoclosure () -> String, line: Int = #line) {}
}

//@ verify
//@ ensures \result == 0
func trappingDiagnosticArg(_ xs: [Int]) -> Int {
  AppLog.warn("first = \(xs[0])")
  return 0
}
