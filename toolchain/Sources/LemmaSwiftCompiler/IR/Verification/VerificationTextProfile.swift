// Which model of Swift text a proof is made under. This is part of the proof input, not an
// emitter preference: the admitted text domain decides what `==` and `.count` mean, so changing
// it changes what a successful proof says. Each case is one rung of the ladder in
// DESIGN_SWIFT_STRINGS.md; asking for a rung that is not here is a configuration request,
// never a silent reinterpretation.

public enum VerificationTextProfile: String, Codable, CaseIterable, Equatable, Sendable {
  /// ASCII scalars excluding carriage return. On this domain Swift's canonical-equivalence
  /// equality is sequence equality and every admitted scalar is one grapheme cluster, so
  /// Dafny's `==` and `|s|` are exact. CR is excluded because CR-LF is one Swift `Character`
  /// and two Dafny characters.
  case asciiNoCR

  /// Every Swift `String`, modelled as its Unicode scalar sequence — exactly the domain of
  /// Dafny's `string` under the pinned `unicode-char = true`, so no value is excluded and
  /// nothing about the domain is trusted. What the model decides is scalar and UTF-8 byte
  /// counts; Swift's canonical-equivalence `==`, grapheme `.count`, and the affix queries are
  /// refused, because a scalar sequence does not determine them.
  case utf8Bytes

  /// The versioned identity stamped into headers, manifests, and freshness hashes. The suffix
  /// moves when the profile's admitted domain or operations change meaning.
  public var profileIdentity: String {
    switch self {
    case .asciiNoCR: "ascii-no-cr-1"
    case .utf8Bytes: "utf8-bytes-1"
    }
  }

  /// The header sentence a generated proof carries, stating what the profile does not claim.
  public var headerDescription: String {
    switch self {
    case .asciiNoCR:
      "text admitted as ASCII without CR; caller validation of that domain is trusted"
    case .utf8Bytes:
      "text modelled as its Unicode scalar sequence; scalar and UTF-8 byte counts are exact, "
        + "Swift equality and grapheme count are refused; no caller premise"
    }
  }
}

// The admission decisions a profile owns. The resolver and the backend ask these questions
// instead of testing the case, so a new rung answers each of them in one place.
extension VerificationTextProfile {
  /// Whether a decoded literal value lies in the profile's domain.
  public func admitsLiteral(_ value: String) -> Bool {
    switch self {
    case .asciiNoCR: ASCII.isTextDomainValue(value)
    case .utf8Bytes: true
    }
  }

  /// Whether Dafny's sequence `==` is Swift's `==` on this domain. Swift compares strings by
  /// canonical equivalence, which is scalar equality only when no two distinct admitted
  /// sequences are equivalent — true of ASCII, false of arbitrary text.
  public var admitsEquality: Bool {
    switch self {
    case .asciiNoCR: true
    case .utf8Bytes: false
    }
  }

  /// Whether `|s|` is Swift's `.count`, which counts grapheme clusters. Only a domain where every
  /// scalar is its own cluster makes that exact.
  public var admitsGraphemeCount: Bool {
    switch self {
    case .asciiNoCR: true
    case .utf8Bytes: false
    }
  }

  /// Whether `hasPrefix`/`hasSuffix` may be modelled as sequence affix tests. Swift decides them
  /// by canonical equivalence, so they need what equality needs.
  public var admitsAffixQueries: Bool {
    switch self {
    case .asciiNoCR: true
    case .utf8Bytes: false
    }
  }
}
