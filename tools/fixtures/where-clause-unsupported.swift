//@ verify
func compareOrdered<T>(_ a: T, _ b: T) -> Bool where T: Comparable {
  return a < b
}
