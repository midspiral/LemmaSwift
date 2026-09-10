//@ verify
//@ requires value < 9223372036854775807
//@ ensures \result == value + 1
func incrementWithPrecondition(_ value: Int) -> Int {
  return value + 1
}

//@ verify
func uncheckedCall(_ value: Int) -> Int {
  return incrementWithPrecondition(value)
}
