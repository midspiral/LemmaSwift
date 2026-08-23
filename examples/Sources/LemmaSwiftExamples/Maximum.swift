// Adapted from LemmaScript/examples/maxElement.ts.

//@ contract Returns an element that is at least every value in a nonempty array.
//@ pure
//@ verify
//@ requires values.length > 0
//@ ensures forall(index: nat, index < values.length ==> values[index] <= \result)
//@ ensures exists(index: nat, index < values.length && values[index] == \result)
public func maximum(_ values: [Int]) -> Int {
  //@ type index nat
  var result = values[0]
  var index = 1
  while index < values.count {
    //@ invariant 1 <= index && index <= values.length
    //@ invariant forall(visited: nat, visited < index ==> values[visited] <= result)
    //@ invariant exists(visited: nat, visited < index && values[visited] == result)
    //@ decreases values.length - index
    if values[index] > result {
      result = values[index]
    }
    index = index + 1
  }
  return result
}
