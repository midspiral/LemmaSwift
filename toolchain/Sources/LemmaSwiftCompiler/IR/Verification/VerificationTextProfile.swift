// Which model of Swift text a proof is made under. This is part of the proof input, not an
// emitter preference: the admitted text domain decides what `==` and `.count` mean, so changing
// it changes what a successful proof says. Each case is one rung of the ladder in
// DESIGN_SWIFT_STRINGS.md; asking for a rung that is not here is a configuration request,
// never a silent reinterpretation.

import LemmaSwiftUnicode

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

  /// The scalar model of `utf8Bytes` plus Swift's `==`: canonical equivalence, decided by
  /// equality of NFC normal forms. Normalization is a versioned trusted summary — the
  /// toolchain's own UAX #15 implementation over pinned Unicode tables, conformance-tested,
  /// whose per-literal results reach Dafny as axioms of an opaque `NFC` function. Grapheme
  /// `.count`, `Character`, the affix queries, and String keys stay refused: they need
  /// segmentation, which this rung does not model.
  case unicodeNFC

  /// `unicodeNFC` plus segmentation: `.count`, `Character`, and the affix queries are extended
  /// grapheme clusters, through a second trusted summary — the toolchain's UAX #29
  /// implementation over the tables of every supported Unicode version, each conformance-tested,
  /// the host Swift checked against one of them — whose per-literal clusters reach Dafny as
  /// axioms of an opaque `Clusters` function, so a literal is admitted only when every version
  /// segments it alike. String keys stay refused.
  case grapheme

  /// The versioned identity stamped into headers, manifests, and freshness hashes. The suffix
  /// moves when the profile's admitted domain or operations change meaning; the NFC identity
  /// also carries the Unicode tables it trusted, so a table change invalidates old proofs.
  public var profileIdentity: String {
    switch self {
    case .asciiNoCR: "ascii-no-cr-1"
    case .utf8Bytes: "utf8-bytes-1"
    case .unicodeNFC:
      "unicode-nfc-1+ucd\(UnicodeTables.version)-\(UnicodeTables.fingerprint.prefix(12))"
    case .grapheme:
      "grapheme-1+ucd\(UnicodeTables.version)-\(UnicodeTables.fingerprint.prefix(8))"
        + "+seg\(Self.segmentationRange)-\(Self.segmentationFingerprintPrefixes)"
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
    case .unicodeNFC:
      "text modelled as its Unicode scalar sequence; equality is canonical equivalence through "
        + "a TRUSTED normalization summary (Unicode \(UnicodeTables.version) tables "
        + "\(UnicodeTables.fingerprint.prefix(12)), UAX #15 conformance-tested); grapheme count "
        + "and affix queries are refused; no caller premise"
    case .grapheme:
      "text modelled as its Unicode scalar sequence; equality is canonical equivalence and "
        + "count, Character, and affix queries are extended grapheme clusters, both through "
        + "TRUSTED summaries (Unicode \(UnicodeTables.version) normalization tables "
        + "\(UnicodeTables.fingerprint.prefix(8)); segmentation tables for Unicode "
        + "\(Self.segmentationRange), \(Self.segmentationFingerprintPrefixes); UAX #15 and "
        + "UAX #29 conformance-tested; literals admitted only where every version segments "
        + "alike); no caller premise"
    }
  }
}

/// How `.count` on a string is modelled under a profile.
public enum TextCountModel: Equatable, Sendable {
  /// `|s|`: every admitted scalar is its own grapheme cluster.
  case scalarSequence
  /// `GraphemeCount(s)`, through the opaque, trusted `Clusters` summary.
  case segmentation
  /// The profile cannot decide Swift's `.count`, so it is refused.
  case unavailable
}

/// How `hasPrefix`/`hasSuffix` are modelled under a profile. Swift decides them Character by
/// Character under canonical equivalence — `"x\u{300}\u{301}"` does not have the prefix
/// `"x\u{300}"` — so they need segmentation wherever a scalar is not its own cluster.
public enum TextAffixModel: Equatable, Sendable {
  case sequence
  case segmentation
  case unavailable
}

/// How Swift's `==` on strings is modelled under a profile.
public enum TextEqualityModel: Equatable, Sendable {
  /// Dafny's sequence `==` is Swift's `==`: the domain admits no two distinct equivalent strings.
  case sequence
  /// Swift's `==` is equality of NFC normal forms, spelled through an opaque `NFC` function.
  case canonicalNormalization
  /// The profile cannot decide Swift's `==`, so it is refused.
  case unavailable
}

// The admission decisions a profile owns. The resolver and the backend ask these questions
// instead of testing the case, so a new rung answers each of them in one place.
extension VerificationTextProfile {
  /// Whether a decoded literal value lies in the profile's domain.
  public func admitsLiteral(_ value: String) -> Bool { literalRefusal(value) == nil }

  /// What `==` on two strings means here. Swift compares by canonical equivalence, which is
  /// scalar equality only when no two distinct admitted sequences are equivalent.
  public var stringEquality: TextEqualityModel {
    switch self {
    case .asciiNoCR: .sequence
    case .utf8Bytes: .unavailable
    case .unicodeNFC, .grapheme: .canonicalNormalization
    }
  }

  /// What `.count` on a string means here: Swift counts grapheme clusters.
  public var textCount: TextCountModel {
    switch self {
    case .asciiNoCR: .scalarSequence
    case .utf8Bytes, .unicodeNFC: .unavailable
    case .grapheme: .segmentation
    }
  }

  /// What `hasPrefix`/`hasSuffix` mean here.
  public var affixQueries: TextAffixModel {
    switch self {
    case .asciiNoCR: .sequence
    case .utf8Bytes, .unicodeNFC: .unavailable
    case .grapheme: .segmentation
    }
  }

  /// Whether `Character` is a type here: one extended grapheme cluster, which only a profile
  /// that models segmentation can describe.
  public var admitsCharacter: Bool {
    switch self {
    case .asciiNoCR, .utf8Bytes, .unicodeNFC: false
    case .grapheme: true
    }
  }

  /// Whether text is the full scalar sequence, so counts are `|s|` and `UTF8Length` rather
  /// than the ASCII coincidence of the two.
  public var isScalarModel: Bool {
    switch self {
    case .asciiNoCR: false
    case .utf8Bytes, .unicodeNFC, .grapheme: true
    }
  }
}
