// Paired with the LemmaScript fixture: contracts, branches, locals, and calls.

//@ verify
//@ pure
//@ requires value >= 0
//@ requires value <= 100
//@ ensures \result == value + 1
func increment(_ value: Int) -> Int {
  return value + 1
}

//@ verify
//@ pure
//@ requires value >= 0
//@ requires value <= 100
//@ ensures \result >= value
//@ ensures \result <= value + 1
func maybeIncrement(_ value: Int, _ enabled: Bool) -> Int {
  var next = value
  if enabled {
    next = increment(value)
  }
  return next
}

//@ verify
//@ pure
//@ requires value >= -100
//@ requires value <= 100
//@ ensures \result >= 0
//@ ensures \result <= 100
func magnitude(_ value: Int) -> Int {
  if value < 0 {
    return -value
  } else {
    return value
  }
}

//@ verify
//@ pure
//@ ensures \result == !value
func invert(_ value: Bool) -> Bool {
  let opposite = !value
  return opposite
}
