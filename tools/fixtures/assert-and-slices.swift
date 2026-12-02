//@ verify
//@ requires n >= 0 && n <= 100
//@ ensures \result.count == n
//@ ensures forall(i: int, 0 <= i && i < n ==> \result[i] == value)
func makeFilled(_ value: Int, _ n: Int) -> [Int] {
  assert(n >= 0)
  precondition(n <= 100)
  return Array(repeating: value, count: n)
}

//@ verify
//@ requires a.count > 0 && a.count < 1000
//@ requires 0 <= pivot && pivot <= a.count
//@ ensures \result.count == a.count * 2
//@ ensures forall(i: int, 0 <= i && i < a.count - pivot ==> \result[i] == a[pivot + i])
//@ ensures forall(i: int, 0 <= i && i < pivot ==> \result[a.count - pivot + i] == a[i])
//@ ensures forall(i: int, a.count <= i && i < a.count * 2 ==> \result[i] == nil)
func rotateAndDouble(_ a: [Int?], _ pivot: Int) -> [Int?] {
  assert(0 <= pivot && pivot <= a.count)
  return Array(a[pivot...] + a[..<pivot] + Array(repeating: nil, count: a.count))
}

//@ verify
//@ requires divisor > 0
//@ requires x >= 0 && x < 10000
//@ ensures \result >= 0 && \result < divisor
func wrapIndex(_ x: Int, _ divisor: Int) -> Int {
  var v = x
  v += 1
  v %= divisor
  return v
}

//@ verify
//@ pure
//@ ensures \result != nil ==> (0 <= \result! && \result! < xs.count && xs[\result!] == target)
func findPos(_ xs: [Int], _ target: Int) -> Int? {
  return xs.firstIndex(of: target)
}
