indirect enum Peano {
  case zero
  case successor(Peano)
}

//@ verify
//@ ensures \result == 0
func wrong(_ value: Peano) -> Int {
  switch value {
  case .zero: return 0
  case .successor: return 1
  }
}
