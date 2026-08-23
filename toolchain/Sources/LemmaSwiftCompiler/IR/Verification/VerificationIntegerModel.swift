// How verification interprets Swift's fixed-width integer arithmetic. This is part of the
// proof input, not an emitter preference: changing it changes what a successful proof means.

public enum VerificationIntegerModel: String, Codable, CaseIterable, Equatable, Sendable {
  /// LemmaScript-aligned mathematical integers. Ordinary overflow is outside the proof claim.
  case mathematical
  /// Swift's trapping fixed-width arithmetic. Every possible overflow becomes an obligation.
  case swiftChecked
}
