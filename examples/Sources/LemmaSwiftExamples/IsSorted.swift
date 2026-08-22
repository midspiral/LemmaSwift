// Adapted from LemmaScript/examples/isSorted.ts.

//@ contract Reports exactly when adjacent values are nondecreasing.
//@ pure
//@ verify
//@ requires values.length > 0
//@ ensures \result ==> forall(index, 0 <= index && index < values.length - 1 ==> values[index] <= values[index + 1])
//@ ensures !\result ==> exists(index, 0 <= index && index < values.length - 1 && values[index] > values[index + 1])
public func isSorted(_ values: [Int]) -> Bool {
  var index = 0
  //@ invariant 0 <= index && index < values.length
  //@ invariant forall(visited, 0 <= visited && visited < index ==> values[visited] <= values[visited + 1])
  //@ decreases values.length - index
  while index < values.count - 1 {
    if values[index] > values[index + 1] {
      return false
    }
    index = index + 1
  }
  return true
}
