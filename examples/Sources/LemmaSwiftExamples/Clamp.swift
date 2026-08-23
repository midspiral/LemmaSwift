// Adapted from LemmaScript/examples/clamp.ts.

//@ contract Clamps a value to the inclusive interval from lowerBound through upperBound.
//@ pure
//@ verify
//@ requires lowerBound <= upperBound
//@ ensures lowerBound <= \result && \result <= upperBound
public func clamp(_ value: Int, lowerBound: Int, upperBound: Int) -> Int {
  var result = value
  if result < lowerBound {
    result = lowerBound
  }
  if result > upperBound {
    result = upperBound
  }
  return result
}
