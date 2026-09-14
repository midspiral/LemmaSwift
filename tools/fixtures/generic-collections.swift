// Swift Array mutation is local value mutation; Dafny receives sequence updates.

//@ verify
//@ pure
//@ requires index >= 0
//@ requires index < values.count
//@ ensures \result.count == values.count
func setAt<T>(_ values: [T], _ index: Int, _ value: T) -> [T] {
  var copy = values
  copy[index] = value
  return copy
}

//@ verify
//@ pure
//@ requires index >= 0
//@ requires index < values.count
//@ ensures \result.count == values.count - 1
func removeAt<T>(_ values: [T], _ index: Int) -> [T] {
  var copy = values
  copy.remove(at: index)
  return copy
}

//@ verify
//@ pure
//@ requires values.count > 0
//@ ensures \result.count == values.count
func replaceFirst(_ values: [Int], _ value: Int) -> [Int] {
  return setAt(values, 0, value)
}

//@ verify
//@ pure
//@ requires values.count > 0
//@ ensures \result.count == values.count - 1
func removeFirst(_ values: [Bool]) -> [Bool] {
  return removeAt(values, 0)
}
