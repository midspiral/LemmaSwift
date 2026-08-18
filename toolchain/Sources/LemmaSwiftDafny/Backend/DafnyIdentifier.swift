// Swift names are not Dafny names. This is the only place that decides how one becomes the
// other, so a name printed in a signature and the same name printed in a recursive call in
// an `ensures` clause can never disagree.

/// A qualified Swift name rewritten as a Dafny identifier.
enum DafnyIdentifier {
  /// `WordRules.remainingAttempts` becomes `WordRules_remainingAttempts`.
  ///
  /// Returns nil rather than sanitising anything it does not recognise: emitting a
  /// mangled-but-wrong name would produce Dafny that verifies a different function.
  static func mangled(_ qualifiedName: String) -> String? {
    guard !qualifiedName.isEmpty else { return nil }
    let candidate = qualifiedName.replacingOccurrences(of: ".", with: "_")
    guard let first = candidate.unicodeScalars.first, isIdentifierStart(first) else { return nil }
    guard candidate.unicodeScalars.allSatisfy(isIdentifierContinue) else { return nil }
    return candidate
  }

  private static func isIdentifierStart(_ scalar: Unicode.Scalar) -> Bool {
    (scalar >= "A" && scalar <= "Z") || (scalar >= "a" && scalar <= "z") || scalar == "_"
  }

  private static func isIdentifierContinue(_ scalar: Unicode.Scalar) -> Bool {
    isIdentifierStart(scalar) || (scalar >= "0" && scalar <= "9")
  }
}
