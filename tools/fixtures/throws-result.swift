enum ParseError: Error, Equatable, Hashable {
  case empty
  case negative(Int)
  case overflow
}

//@ verify
//@ pure
//@ ensures x < 0 ==> \result == .failure(.negative(x))
//@ ensures x >= 0 ==> \result == .success(x)
func requireNonNegative(_ x: Int) throws(ParseError) -> Int {
  if x < 0 {
    throw .negative(x)
  }
  return x
}

//@ verify
//@ pure
//@ requires -1000000 <= a && a <= 1000000 && -1000000 <= b && b <= 1000000
//@ ensures a >= 0 && b >= 0 ==> \result == .success(a + b)
//@ ensures a < 0 ==> \result == .failure(.negative(a))
func sumNonNegative(_ a: Int, _ b: Int) throws(ParseError) -> Int {
  let x = try requireNonNegative(a)
  let y = try requireNonNegative(b)
  return x + y
}

//@ verify
//@ pure
//@ requires -1000000 <= a && a <= 1000000 && -1000000 <= b && b <= 1000000
//@ ensures a >= 0 && b >= 0 ==> \result == .success(a + b)
func inlineTrySum(_ a: Int, _ b: Int) throws(ParseError) -> Int {
  try requireNonNegative(a) + requireNonNegative(b)
}

//@ verify
//@ pure
//@ ensures xs.isEmpty ==> \result == .failure(.empty)
//@ ensures !xs.isEmpty && xs[0] >= 0 ==> \result == .success(xs[0])
func headNonNegative(_ xs: [Int]) throws(ParseError) -> Int {
  if xs.isEmpty {
    throw .empty
  }
  return try requireNonNegative(xs[0])
}

//@ verify
//@ pure
//@ ensures switch \result { case .success(_): !xs.isEmpty; case .failure(let e): xs.isEmpty && e == .empty }
func checkNotEmpty(_ xs: [Int]) throws(ParseError) {
  if xs.isEmpty {
    throw .empty
  }
}

//@ verify
//@ pure
//@ ensures xs.isEmpty ==> \result == .failure(.empty)
//@ ensures !xs.isEmpty ==> \result == .success(xs.count)
func validatedCount(_ xs: [Int]) throws(ParseError) -> Int {
  try checkNotEmpty(xs)
  return xs.count
}

//@ verify
//@ requires x > -1000000
//@ ensures x < 0 ==> \result == -x
//@ ensures x >= 0 ==> \result == x
func absViaDoCatch(_ x: Int) -> Int {
  do {
    return try requireNonNegative(x)
  } catch ParseError.negative(let n) {
    return -n
  } catch {
    return 0
  }
}

//@ verify
//@ ensures x < 0 ==> \result == 0
//@ ensures x >= 0 ==> \result == x
func clampViaCatchAll(_ x: Int) -> Int {
  do {
    return try requireNonNegative(x)
  } catch {
    return 0
  }
}

//@ verify
//@ pure
//@ ensures x < 0 ==> \result == nil
//@ ensures x >= 0 ==> \result == x
func optionalViaTryQuestion(_ x: Int) -> Int? {
  try? requireNonNegative(x)
}

//@ verify
//@ pure
//@ ensures switch r { case .success(let v): \result == v; case .failure(_): \result == fallback }
func unwrapOrDefault(_ r: Result<Int, ParseError>, _ fallback: Int) -> Int {
  switch r {
  case .success(let v):
    return v
  case .failure(_):
    return fallback
  }
}

//@ verify
//@ pure
//@ ensures \result == r
func roundTripResultGet(_ r: Result<Int, ParseError>) throws(ParseError) -> Int {
  try r.get()
}

//@ verify
//@ ensures x < 0 ==> \result == 2
//@ ensures x >= 0 ==> \result == x
func implicitErrorCatch(_ x: Int) -> Int {
  do {
    return try requireNonNegative(x)
  } catch {
    return error == .empty ? 1 : 2
  }
}

//@ verify
//@ ensures xs.isEmpty ==> \result == .success(0)
//@ ensures !xs.isEmpty && xs[0] < 0 ==> \result == .failure(.negative(xs[0]))
//@ ensures !xs.isEmpty && xs[0] >= 0 ==> \result == .success(xs[0])
func partialCatchRethrows(_ xs: [Int]) throws(ParseError) -> Int {
  do {
    return try headNonNegative(xs)
  } catch ParseError.empty {
    return 0
  }
}

struct Validator: Equatable {
  let limit: Int

  //@ verify
  //@ pure
  //@ ensures x > limit ==> \result == .failure(.overflow)
  //@ ensures x <= limit ==> \result == .success(x)
  func checkLimit(_ x: Int) throws(ParseError) -> Int {
    if x > limit {
      throw .overflow
    }
    return x
  }
}

