// Names the emitter generates, and therefore names a Swift program may not use.
//
// The backend introduces `lemmaIndex0`, `lemmaIndex1`, and similar names for quantifier and loop
// binders. A Swift binding with one of those names could be captured by a generated binder and make
// the proof about the wrong value. Reserving the prefix once is cheaper than guarding every such
// generated name against every user name in scope. Method results use a separately freshened `res`.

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
