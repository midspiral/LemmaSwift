// Adapted from LemmaScript/examples/linearSearch.ts.

//@ contract Returns the first matching index, or -1 when the target is absent.
//@ pure
//@ verify
//@ ensures -1 <= \result && \result < values.length
//@ ensures \result >= 0 ==> values[\result] == target
//@ ensures \result == -1 ==> forall(index, 0 <= index && index < values.length ==> values[index] != target)
public func linearSearch(_ values: [Int], target: Int) -> Int {
  var index = 0
  //@ invariant 0 <= index && index <= values.length
  //@ invariant forall(visited, 0 <= visited && visited < index ==> values[visited] != target)
  //@ decreases values.length - index
  while index < values.count {
    if values[index] == target {
      return index
    }
    index = index + 1
  }
  return -1
}
