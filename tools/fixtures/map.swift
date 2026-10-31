//@ verify
//@ ensures \result.length == values.length
//@ ensures forall(i: int, 0 <= i && i < values.length ==> \result[i] == values[i])
//@ ensures \result == values
func mapIdentity(_ values: [Int]) -> [Int] {
  values.map { value in value }
}

//@ verify
//@ ensures \result.length == values.length
//@ ensures forall(i: int, 0 <= i && i < values.length ==> \result[i] == (values[i] >= limit))
func mapThreshold(_ values: [Int], _ limit: Int) -> [Bool] {
  values.map { value in value >= limit }
}

//@ verify
//@ ensures \result.length == values.length
//@ ensures forall(i: int, 0 <= i && i < values.length ==> \result[i] == (enabled == (values[i] >= lower && values[i] <= upper)))
func mapRange(_ values: [Int], _ lower: Int, _ upper: Int, _ enabled: Bool) -> [Bool] {
  values.map { value in enabled == (value >= lower && value <= upper) }
}

//@ verify
//@ ensures \result.length == values.length
//@ ensures forall(i: int, 0 <= i && i < values.length ==> \result[i] == -1)
func mapNegative(_ values: [Int]) -> [Int] {
  values.map({ value in return -1 })
}

//@ verify
//@ ensures \result.length == values.length
//@ ensures forall(i: int, 0 <= i && i < values.length ==> \result[i] == 7)
func mapConstant(_ values: [Int]) -> [Int] {
  values.map { value in 7 }
}

//@ verify
//@ ensures \result.length == values.length
//@ ensures forall(i: int, 0 <= i && i < values.length ==> \result[i] == -9223372036854775808)
func mapMinimum(_ values: [Int]) -> [Int] {
  values.map { value in -9223372036854775808 }
}

//@ verify
//@ ensures \result.length == values.length
//@ ensures forall(i: int, 0 <= i && i < values.length ==> \result[i] == replacement)
func mapCaptured(_ values: [Int], _ replacement: Int) -> [Int] {
  values.map { value in replacement }
}

//@ verify
//@ ensures \result.length == values.length
//@ ensures forall(i: int, 0 <= i && i < values.length ==> \result[i] == enabled)
func mapCapturedBool(_ values: [Int], _ enabled: Bool) -> [Bool] {
  values.map { value in enabled }
}

//@ verify
//@ ensures \result.length == values.length
//@ ensures forall(i: int, 0 <= i && i < values.length ==> \result[i])
func mapTrue(_ values: [Int]) -> [Bool] {
  values.map { value in true }
}

//@ verify
//@ ensures \result.length == values.length
//@ ensures forall(i: int, 0 <= i && i < values.length ==> !\result[i])
func mapFalse(_ values: [Int]) -> [Bool] {
  values.map { value in false }
}

//@ verify
//@ ensures \result == values
func mapShadow(_ values: [Int], _ value: Int) -> [Int] {
  values.map { value in value }
}

//@ verify
//@ ensures \result.length == values.length
//@ ensures forall(i: int, 0 <= i && i < values.length ==> \result[i] == (values[i] == threshold))
func mapSnapshot(_ values: [Int], _ threshold: Int) -> [Bool] {
  let answer = values.map { value in value == threshold }
  var values = values
  var threshold = threshold
  values = []
  threshold = 0
  if values.count != threshold { return [] }
  return answer
}

//@ verify
//@ ensures \result.length == values.length
//@ ensures forall(i: int, 0 <= i && i < values.length ==> \result[i] == (values[i] < limit))
func mapTwoResults(_ values: [Int], _ limit: Int) -> [Bool] {
  let identity = values.map { value in value }
  let flags = values.map { value in value < limit }
  if identity.count == flags.count { return flags }
  return []
}
