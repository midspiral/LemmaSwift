struct Counter {
  var value: Int

  //@ verify
  //@ requires value < 1000
  //@ ensures value == \old(value) + 1
  //@ ensures \result == \old(value)
  mutating func bump() -> Int {
    let prev = self.value
    self.value += 1
    return prev
  }

  //@ verify
  //@ requires n >= 0 && n <= 100
  //@ requires value >= 0 && value <= 1000
  //@ ensures value == \old(value) + n
  mutating func addRepeated(_ n: Int) {
    var i = 0
    //@ invariant 0 <= i && i <= n
    //@ invariant value == \old(value) + i
    //@ decreases n - i
    while i < n {
      self.value += 1
      i += 1
    }
  }
}
