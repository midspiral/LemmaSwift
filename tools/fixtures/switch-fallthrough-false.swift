enum Step { case a, b, c }

//@ verify
//@ ensures \result == 2
func badFallthrough(_ s: Step) -> Int {
  switch s {
  case .a:
    fallthrough
  case .b:
    return 1
  case .c:
    return 2
  }
}
