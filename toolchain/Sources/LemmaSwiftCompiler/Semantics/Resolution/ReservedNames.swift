// Names the emitter generates, and therefore names a Swift program may not use.
//
// The backend introduces `lemmaResult` for a method's out-parameter and `lemmaIndex0`, `lemmaIndex1`
// and so on for quantifier binders, and every feature still to come adds more of the same family.
// A Swift parameter called `lemmaResult` would be captured by the generated one and the proof
// would be about the wrong value, silently. Reserving the prefix once is cheaper than guarding
// each generated name against every user name in scope.

enum ReservedNames {
  static let generatedPrefix = "lemma"

  static func isReserved(_ name: String) -> Bool {
    name.hasPrefix(generatedPrefix)
  }

  static func message(for name: String) -> String {
    "'\(name)' starts with '\(generatedPrefix)', which the verifier reserves for the names it "
      + "generates. Rename it."
  }
}
