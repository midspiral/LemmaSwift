// Valid Swift, but this inductive datatype has no finite constructor tree.
// Translation succeeds; Dafny must reject the datatype, not assume a value.
indirect enum Endless {
  case next(Endless)
}

//@ verify
func identity(_ value: Endless) -> Endless { value }
