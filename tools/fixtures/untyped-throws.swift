enum SimpleError: Error {
  case boom
}

//@ verify
//@ ensures switch \result { case .success(let v): x >= 0 && v == x; case .failure: x < 0 }
func untypedThrows(_ x: Int) throws -> Int {
  if x < 0 { throw SimpleError.boom }
  return x
}
