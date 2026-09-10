// Valid Swift and valid translation; the deliberately false contract must fail.
//@ verify
//@ pure
//@ requires value >= 0
//@ requires value <= 100
//@ ensures \result == value + 1
func unchanged(_ value: Int) -> Int {
  return value
}
