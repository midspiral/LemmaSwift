//@ verify
//@ ensures \result == exists(i: int, 0 <= i && i < values.length && values[i] >= lower && values[i] <= upper && enabled)
func containsRange(_ values: [Int], _ lower: Int, _ upper: Int, _ enabled: Bool) -> Bool {
  values.contains { value in value >= lower && value <= upper && !(value > upper) && enabled == true && enabled != false }
}

//@ verify
//@ ensures \result == exists(i: int, 0 <= i && i < values.length && (values[i] == -1 || values[i] < -2))
func containsNegative(_ values: [Int]) -> Bool {
  values.contains(where: { value in return value == -1 || !(value >= -2) })
}

//@ verify
//@ ensures \result == exists(i: int, 0 <= i && i < values.length && values[i] == -9223372036854775808)
func containsMinimum(_ values: [Int]) -> Bool {
  values.contains { value in value == -9223372036854775808 }
}

//@ verify
//@ ensures \result == exists(i: int, 0 <= i && i < values.length && values[i] == 7)
func containsShadow(_ values: [Int], _ value: Int) -> Bool {
  values.contains { value in value == 7 }
}

//@ verify
//@ ensures \result == (values.length > 0)
func containsAny(_ values: [Int]) -> Bool {
  values.contains { value in true }
}

//@ verify
//@ ensures \result == exists(i: int, 0 <= i && i < values.length && values[i] != threshold)
func containsSnapshot(_ values: [Int], _ threshold: Int) -> Bool {
  let answer = values.contains { value in value != threshold }
  var values = values
  var threshold = threshold
  values = []
  threshold = 0
  return answer && values.count == 0 && threshold == 0
}
