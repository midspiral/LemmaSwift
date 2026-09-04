// The cross-version rule the grapheme profile rests on. Dafny learns a literal's clusters as an
// axiom, and an axiom must hold on every runtime a proof claims — so a literal is admitted only
// when every supported Unicode version segments it alike. Everything Dafny knows about any
// other string is the shape of a segmentation, which no version changes.

extension GraphemeSegmentation {
  /// The clusters of `text` when every supported Unicode version agrees on them, else nil.
  public static func stableClusters(_ text: String) -> [String]? {
    let answers = SegmentationTables.supported.map { clusters(text, tables: $0) }
    guard let first = answers.first, answers.allSatisfy({ $0 == first }) else { return nil }
    return first
  }

  /// How each supported version counts `text`, for the diagnostic that names a disagreement.
  public static func countsByVersion(_ text: String) -> String {
    SegmentationTables.supported
      .map { "\($0.unicodeVersion): \(count(text, tables: $0))" }
      .joined(separator: ", ")
  }
}
