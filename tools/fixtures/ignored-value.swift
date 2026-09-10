// A value expression in an ordinary branch is discarded, not returned.
// Mistaking it for an implicit return would incorrectly prove this contract.
//@ verify
//@ requires value > 0
//@ ensures \result == 1
func ignoredValue(_ value: Int) -> Int {
  if value > 0 {
    1
  }
  return 0
}
