// Adapted from LemmaScript/examples/isSorted.ts.

//@ contract Reports exactly when adjacent values are nondecreasing.
//@ pure
//@ verify
//@ requires values.length > 0
//@ ensures \result ==> forall(index: nat, index < values.length - 1 ==> values[index] <= values[index + 1])
//@ ensures !\result ==> exists(index: nat, index < values.length - 1 && values[index] > values[index + 1])
public func isSorted(_ values: [Int]) -> Bool {
  //@ type index nat
  var index = 0
  while index < values.count - 1 {
    //@ invariant index < values.length
    //@ invariant forall(visited: nat, visited < index ==> values[visited] <= values[visited + 1])
    //@ decreases values.length - index
    if values[index] > values[index + 1] {
      return false
    }
    index = index + 1
  }
  return true
}
