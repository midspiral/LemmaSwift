//@ verify
//@ requires a.count >= 2
//@ ensures \result.count == a.count - 1
//@ ensures \result[0] == a[1]
func swapAndPop(_ a: [Int]) -> [Int] {
  var xs = a
  xs.swapAt(0, 1)
  let popped = xs.removeLast()
  if xs.count > 0 && popped == a[a.count - 1] {
    return xs
  }
  return xs
}

//@ verify
//@ requires a.count >= k && k >= 0
//@ ensures \result.count == a.count - k
func dropTail(_ a: [Int], _ k: Int) -> [Int] {
  var xs = a
  xs.removeLast(k)
  return xs
}

//@ verify
//@ ensures \result == a.count
func countViaIndices(_ a: [Int]) -> Int {
  var n = 0
  for i in a.indices {
    //@ invariant 0 <= i && i <= a.count
    //@ invariant n == i
    let next = a.index(i, offsetBy: 1)
    if next <= a.endIndex {
      n = n + 1
    }
  }
  return n
}

//@ verify
//@ pure
//@ ensures \result == (UInt8(48)...UInt8(57))
func asciiDigitRange() -> ClosedRange<UInt8> {
  UInt8(ascii: "0")...UInt8(ascii: "9")
}
