//@ verify
//@ ensures \result == value / 2
func divide(_ value: Int) -> Int {
  return value / 2
}

//@ verify
//@ ensures \result == -2
func negativeQuotient() -> Int { -7 / 3 }

//@ verify
//@ ensures \result == -1
func negativeRemainder() -> Int { -7 % 3 }
