// Adapted from LemmaScript/examples/linearSearch.ts.

//@ contract Returns the first matching index, or -1 when the target is absent.
//@ pure
//@ verify
//@ ensures -1 <= \result && \result < values.length
//@ ensures \result >= 0 ==> values[\result] == target
//@ ensures \result == -1 ==> forall(index: nat, index < values.length ==> values[index] != target)
public func linearSearch(_ values: [Int], target: Int) -> Int {
  //@ type index nat
  var index = 0
  while index < values.count {
    //@ invariant index <= values.length
    //@ invariant forall(visited: nat, visited < index ==> values[visited] != target)
    //@ decreases values.length - index
    if values[index] == target {
      return index
    }
    index = index + 1
  }
  return -1
}
