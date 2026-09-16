// Café 👋: helper positions must count UTF-8 bytes, not characters.

//@ verify
//@ pure
//@ ensures \result == value
func __lemma_user_forall_int(_ value: Int) -> Int { value }

//@ verify
//@ ensures forall(i: int, i == i)
//@ ensures forall(i: nat, i >= 0)
//@ ensures exists(i: int, i == -1 && i < 0)
//@ ensures exists(i: nat, i == 0)
//@ ensures forall(i: nat, exists(i: int, i == -1 && i < 0))
//@ ensures exists(i, i == -1 && i < 0)
//@ ensures \result == value
func quantifierHelpers(_ value: Int) -> Int {
  let result = __lemma_user_forall_int(value)
  //@ assert forall(i: nat, i >= 0)
  return result
}
