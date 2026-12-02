struct PairBox {
  let a: Int
  let b: Int

  //@ verify
  //@ ensures \result.a == x && \result.b == x
  init(same x: Int) {
    self.a = x
    self.b = 0
  }
}
