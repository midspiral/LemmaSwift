// The generated Swift helper returns true only for type-checking. Its body
// must never replace the quantified proposition during verification.
//@ verify
//@ ensures exists(i: nat, i < 0)
func falseQuantifier() -> Bool { true }
