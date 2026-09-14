//@ verify
//@ ensures \result >= 0 && \result <= 1
func shadowed(_ value: Int) -> Int {
  if value > 0 {
    let value = 1
    return value
  }
  let value = 0
  return value
}
