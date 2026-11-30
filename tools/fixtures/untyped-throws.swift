enum SimpleError: Error {
  case boom
}

//@ verify
func badUntypedThrows(_ x: Int) throws -> Int {
  if x < 0 { throw SimpleError.boom }
  return x
}
