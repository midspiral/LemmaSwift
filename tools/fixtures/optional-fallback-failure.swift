//@ verify
func optionalFallbackFailure(_ value: Int?, _ divisor: Int) -> Int {
  value ?? (10 / divisor) // The absent case can evaluate division by zero.
}
