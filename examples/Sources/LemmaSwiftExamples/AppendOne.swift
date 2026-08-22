// Adapted from the array-append cases in LemmaScript.

//@ contract Returns the input values followed by one new value.
//@ pure
//@ verify
//@ ensures \result.length == values.length + 1
//@ ensures forall(index, 0 <= index && index < values.length ==> \result[index] == values[index])
//@ ensures \result[values.length] == value
public func appending(_ value: Int, to values: [Int]) -> [Int] {
  var result = values
  result.append(value)
  return result
}
