//@ verify
//@ ensures \result == forall(i: int, 0 <= i && i < values.length ==> (enabled == (values[i] >= lower && values[i] <= upper)))
func allSatisfyRange(_ values: [Int], _ lower: Int, _ upper: Int, _ enabled: Bool) -> Bool {
  values.allSatisfy { value in enabled == (value >= lower && value <= upper) }
}

//@ verify
//@ ensures \result == forall(i: int, 0 <= i && i < values.length ==> (values[i] == -1 || !(values[i] >= -2)))
func allSatisfyNegative(_ values: [Int]) -> Bool {
  values.allSatisfy({ value in return value == -1 || !(value >= -2) })
}

//@ verify
//@ ensures \result == forall(i: int, 0 <= i && i < values.length ==> values[i] == -9223372036854775808)
func allSatisfyMinimum(_ values: [Int]) -> Bool {
  values.allSatisfy { value in value == -9223372036854775808 }
}

//@ verify
//@ ensures \result == forall(i: int, 0 <= i && i < values.length ==> values[i] == 7)
func allSatisfyShadow(_ values: [Int], _ value: Int) -> Bool {
  values.allSatisfy { value in value == 7 }
}

//@ verify
//@ ensures \result
func allSatisfyAlways(_ values: [Int]) -> Bool {
  values.allSatisfy { value in true }
}

//@ verify
//@ ensures \result == (values.length == 0)
func allSatisfyNever(_ values: [Int]) -> Bool {
  values.allSatisfy { value in false }
}

//@ verify
//@ ensures \result == forall(i: int, 0 <= i && i < values.length ==> values[i] != threshold)
func allSatisfySnapshot(_ values: [Int], _ threshold: Int) -> Bool {
  let answer = values.allSatisfy { value in value != threshold }
  var values = values
  var threshold = threshold
  values = []
  threshold = 0
  return answer && values.count == 0 && threshold == 0
}

//@ verify
//@ ensures !\result
func allSatisfyAndContains(_ values: [Int], _ limit: Int) -> Bool {
  values.allSatisfy { value in value >= limit } && values.contains { value in value < limit }
}
