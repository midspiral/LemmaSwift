#if false
struct InactiveGuarded {
  let x: Int

  //@ verify
  //@ pure
  var value: Int { x }
}
#endif
