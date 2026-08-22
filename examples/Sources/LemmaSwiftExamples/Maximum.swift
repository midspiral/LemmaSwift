// Adapted from LemmaScript/examples/maxElement.ts.

//@ contract Returns an element that is at least every value in a nonempty array.
//@ pure
//@ verify
//@ requires values.length > 0
//@ ensures forall(index, 0 <= index && index < values.length ==> values[index] <= \result)
//@ ensures exists(index, 0 <= index && index < values.length && values[index] == \result)
public func maximum(_ values: [Int]) -> Int {
  var result = values[0]
  var index = 1
  //@ invariant 1 <= index && index <= values.length
  //@ invariant forall(visited, 0 <= visited && visited < index ==> values[visited] <= result)
  //@ invariant exists(visited, 0 <= visited && visited < index && values[visited] == result)
  //@ decreases values.length - index
  while index < values.count {
    if values[index] > result {
      result = values[index]
    }
    index = index + 1
  }
  return result
}
