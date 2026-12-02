//@ verify
//@ requires a.count >= 3
func unsafeSliceIndex(_ a: [Int]) -> Int {
  let s = a[1...]
  return s[0]
}
