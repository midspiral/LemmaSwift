//@ verify
func failingAssert(_ x: Int) -> Int {
  assert(x > 0)
  return x
}
