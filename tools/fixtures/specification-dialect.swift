func preserve(_ value: Int) -> Int {
  //@ verify
  //@ ensures \result === value
  let result = value
  return result
}

//@ verify
//@ ensures false && true ==> false
//@ ensures true <==> !false
//@ ensures (true ? true : false) ==> \result
//@ ensures \result === true
func precedence() -> Bool { true }

//@ verify
//@ ensures forall(i: nat, i < values.length ==> values[i] === values[i])
//@ ensures exists(i: int, i === 0)
//@ ensures \result === values.count
func arrayLength(_ values: [Int]) -> Int { values.count }
