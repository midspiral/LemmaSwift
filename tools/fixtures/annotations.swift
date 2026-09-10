//@ contract This unselected declaration remains documentation.
func documented(_ value: Int) -> Int { value }

//@ pure
//@ requires limit >= 0
func sum(_ limit: Int) -> Int {
  //@ verify
  //@ type limit nat
  //@ type result nat
  //@ ensures \result >= 0
  var result = 0
  var index = 0
  //@ invariant result >= 0
  while index < limit {
    //@ invariant index >= 0
    //@ decreases limit - index
    //@ assert result >= 0
    result = result + index
    index = index + 1
  }
  return result
}
