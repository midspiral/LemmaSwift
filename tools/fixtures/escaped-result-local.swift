//@ verify
//@ ensures \result == value
func escapedResultLocal(_ value: Int) -> Int {
  let `result` = value
  return `result`
}
