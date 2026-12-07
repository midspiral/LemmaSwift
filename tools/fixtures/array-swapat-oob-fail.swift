//@ verify
//@ requires a.count >= 1
func badSwap(_ a: [Int]) -> [Int] {
  var xs = a
  xs.swapAt(0, xs.count)
  return xs
}
