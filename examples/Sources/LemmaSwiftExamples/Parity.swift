// Adapted from LemmaScript/examples/iff.ts.

//@ contract Reports exactly when a nonnegative integer is even.
//@ pure
//@ verify
//@ requires value >= 0
//@ ensures \result <==> value % 2 == 0
public func isEven(_ value: Int) -> Bool {
  value % 2 == 0
}

//@ contract Reports exactly when two nonnegative integers have the same parity.
//@ pure
//@ verify
//@ requires left >= 0
//@ requires right >= 0
//@ ensures \result <==> (left % 2 == 0 <==> right % 2 == 0)
public func haveSameParity(_ left: Int, _ right: Int) -> Bool {
  left % 2 == right % 2
}
