// The datatype has a base case, but this function does not make progress.
indirect enum Peano {
  case zero
  case successor(Peano)
}

//@ verify
func spin(_ value: Peano) -> Peano { spin(value) }
