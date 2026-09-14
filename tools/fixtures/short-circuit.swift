//@ verify
//@ requires value < 9223372036854775807
//@ ensures \result == value + 1
func safeIncrement(_ value: Int) -> Int {
  return value + 1
}

//@ verify
//@ ensures \result == (value < 9223372036854775807)
func guardedCall(_ value: Int) -> Bool {
  return value < 9223372036854775807 && safeIncrement(value) > value
}

//@ verify
//@ ensures \result
func skippedOverflow(_ value: Int) -> Bool {
  return true || value + 1 > value
}

//@ verify
//@ ensures !\result
func skippedIndex(_ values: [Int]) -> Bool {
  return false && values[0] == 1
}
