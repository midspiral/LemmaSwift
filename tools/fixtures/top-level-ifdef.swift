#if true
struct TopLevelGuarded {
  let x: Int

  //@ verify
  //@ pure
  //@ ensures \result == self.x
  var value: Int { x }
}
#endif
