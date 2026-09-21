//@ verify
//@ ensures \result == nil
func optionalFalseContract() -> Int?? {
  .some(nil) // This is a present optional with an absent payload, not nil.
}
