//@ verify
func badPop(_ a: [Int]) -> Int {
  var xs = a
  return xs.removeLast()
}
