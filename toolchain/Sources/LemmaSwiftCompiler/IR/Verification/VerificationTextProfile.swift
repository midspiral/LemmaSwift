// The named, versioned interpretation of Swift text carried into verification. Changing any
// semantic ingredient requires a new case rather than silently changing an existing proof claim.

public enum VerificationTextProfile: String, Codable, CaseIterable, Equatable, Sendable {
  /// Swift `String` restricted to ASCII scalar values other than carriage return. On this domain,
  /// Swift canonical equality and grapheme count agree with Dafny scalar-sequence equality and
  /// length when Dafny Unicode characters are enabled.
  case swiftStringASCIIWithoutCRV1

  public static let current = Self.swiftStringASCIIWithoutCRV1

  /// An exhaustive admission point shared by lowering and emission. Adding a profile case cannot
  /// silently inherit today's String lowering: this switch must be updated deliberately first.
  public func requireImplementedSemantics() {
    switch self {
    case .swiftStringASCIIWithoutCRV1: return
    }
  }

  /// The Dafny character representation this profile was defined against. This is part of the
  /// profile identity, not a backend preference.
  public var dafnyUnicodeCharacters: Bool {
    switch self {
    case .swiftStringASCIIWithoutCRV1: true
    }
  }
}
