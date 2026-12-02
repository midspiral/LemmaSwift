struct Counter {
  var value: Int

  //@ verify
  //@ requires value < 1000
  //@ ensures value == \old(value) + 2
  mutating func bumpWrong() {
    self.value += 1
  }
}
