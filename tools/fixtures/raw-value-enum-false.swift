enum Code: Int {
  case a = 1
  case b = 2
}

//@ verify
//@ ensures \result != nil
func falseRawInit(_ x: Int) -> Code? {
  return Code(rawValue: x)
}
