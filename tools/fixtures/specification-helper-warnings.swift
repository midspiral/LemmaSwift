// Café 👋: cloned specification positions must preserve UTF-8 byte offsets.

//@ verify
//@ requires limit >= 0
//@ ensures \result == 0
func specificationHelperWarnings(_ limit: Int) -> Int {
  //@ assert limit >= 0
  let current = limit
  var remaining = current
  //@ invariant remaining >= 0
  //@ decreases remaining
  while remaining > 0 {
    let current = remaining
    //@ assert current > 0
    //@ assume current > 0
    remaining = current - 1
  }
  //@ assert remaining == 0
  return remaining
}
