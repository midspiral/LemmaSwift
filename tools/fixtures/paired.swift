// Corresponds to paired.ts over their stated common integer/array domain.

//@ verify
//@ requires value >= -100
//@ requires value <= 100
//@ ensures \result >= 0
//@ ensures \result == value || \result == -value
func magnitude(_ value: Int) -> Int {
  if value < 0 {
    return -value
  } else {
    return value
  }
}

//@ verify
//@ requires values.count > 0
func head<T>(_ values: [T]) -> T {
  return values[0]
}

//@ verify
//@ ensures \result == values.count
func length<T>(_ values: [T]) -> Int {
  return values.count
}

//@ verify
//@ requires value >= 0
//@ requires value <= 100
//@ ensures \result == value + 1
func increment(_ value: Int) -> Int {
  return value + 1
}
