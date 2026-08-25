// The type vocabulary of the verification IR, the last stage before rendering. Deliberately
// narrower than `SemanticType`: by this point a type is only ever printed, never looked up,
// so `named` carries a resolved name and nothing downstream consults a symbol table again.

/// Every type a lowered program can mention.
public indirect enum VerificationType: Codable, Equatable, Sendable {
  case void
  case boolean
  case boundedInteger(bits: Int, signed: Bool)
  case genericParameter(String)
  case optional(VerificationType)
  case sequence(VerificationType)
  /// Swift's `String`. Modelled as a character sequence, which is faithful only over ASCII —
  /// the backend states that restriction as an obligation rather than assuming it.
  case string
  case character
  case dictionary(key: VerificationType, value: VerificationType)
  case set(element: VerificationType)
  case named(String)
}
