// The attempt-count rule, in its own file because it is machine-verified.
// `lemmaswift check` proves the contracts below against Dafny; keeping the file free of
// declarations the verifier cannot yet handle is what lets that check stay green.

extension WordRules {
  //@ contract The guess number shown to the player: one past the completed guesses, and
  //@ contract never past the last allowed attempt.
  //@ pure
  //@ verify
  //@ requires completed >= 0
  //@ requires maximum > 0
  //@ ensures \result >= 1
  //@ ensures \result <= maximum
  public static func attemptNumber(completed: Int, maximum: Int) -> Int {
    // Tested as `completed >= maximum` rather than clamping `completed + 1`, so the
    // addition is only ever reached when its result is known to fit.
    if completed >= maximum {
      return maximum
    } else {
      return completed + 1
    }
  }
}
