//@ verify
//@ ensures \result.count == values.count
func preserve<T>(_ values: [T]) -> [T] {
  return values
}

//@ verify
//@ ensures \result.count == values.count
func forward<T>(_ values: [T]) -> [T] {
  return preserve(values)
}

//@ verify
//@ ensures \result.count == values.count
func forwardIntegers(_ values: [Int]) -> [Int] {
  return forward(values)
}

//@ verify
//@ ensures \result.count == values.count
func forwardNested(_ values: [[Int]]) -> [[Int]] {
  return forward(values)
}
