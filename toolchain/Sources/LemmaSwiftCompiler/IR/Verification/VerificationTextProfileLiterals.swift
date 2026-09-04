// Which string literals a profile can spell, and how it names its segmentation range. The ASCII
// profile has a value domain. The grapheme profile has none, but Dafny learns each literal's
// clusters as an axiom, and an axiom must hold on every runtime a proof claims — so it spells
// only literals that every supported Unicode version segments alike.

import LemmaSwiftUnicode

/// Why a profile refuses a literal: the diagnostic the resolver reports.
public struct TextLiteralRefusal: Equatable, Sendable {
  public let code: String
  public let message: String
}

extension VerificationTextProfile {
  /// The profile's refusal of `value` as a literal, or nil when it is admitted.
  public func literalRefusal(_ value: String) -> TextLiteralRefusal? {
    switch self {
    case .asciiNoCR where !ASCII.isTextDomainValue(value):
      return TextLiteralRefusal(
        code: "semantic.string.literal-outside-model",
        message:
          "String literal values must be ASCII without carriage return; non-ASCII scalars and "
          + "\\r are outside the \(rawValue) text profile.")
    case .grapheme where GraphemeSegmentation.stableClusters(value) == nil:
      return TextLiteralRefusal(
        code: "semantic.text.literal-unstable-across-unicode",
        message:
          "String literal segments differently across the Unicode versions the \(rawValue) text "
          + "profile supports (\(GraphemeSegmentation.countsByVersion(value)) clusters); its "
          + "clusters would not hold on every runtime, so it is refused.")
    default:
      return nil
    }
  }

  /// `16.0.0..17.0.0`: the Unicode versions whose segmentation the grapheme profile is faithful to.
  static var segmentationRange: String {
    let versions = UnicodeTables.segmentationVersions
    return "\(versions.first ?? "")..\(versions.last ?? "")"
  }

  /// One eight-character fingerprint prefix per supported version, oldest first.
  static var segmentationFingerprintPrefixes: String {
    UnicodeTables.segmentationFingerprints.map { $0.prefix(8) }.joined(separator: ".")
  }
}
