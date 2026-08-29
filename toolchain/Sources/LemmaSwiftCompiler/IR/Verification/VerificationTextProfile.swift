// Which model of Swift text a proof is made under. This is part of the proof input, not an
// emitter preference: the admitted text domain decides what `==` and `.count` mean, so changing
// it changes what a successful proof says. One profile exists today; the enum is the seam a
// wider Unicode profile plugs into as a new value, so asking for one is a configuration
// request, never a silent reinterpretation.

public enum VerificationTextProfile: String, Codable, CaseIterable, Equatable, Sendable {
  /// ASCII scalars excluding carriage return. On this domain Swift's canonical-equivalence
  /// equality is sequence equality and every admitted scalar is one grapheme cluster, so
  /// Dafny's `==` and `|s|` are exact. CR is excluded because CR-LF is one Swift `Character`
  /// and two Dafny characters.
  case asciiNoCR

  /// The versioned identity stamped into headers, manifests, and freshness hashes. The suffix
  /// moves when the profile's admitted domain or operations change meaning.
  public var profileIdentity: String {
    switch self {
    case .asciiNoCR: "ascii-no-cr-1"
    }
  }

  /// The header sentence a generated proof carries, stating what the profile does not claim.
  public var headerDescription: String {
    switch self {
    case .asciiNoCR:
      "text admitted as ASCII without CR; caller validation of that domain is trusted"
    }
  }
}
