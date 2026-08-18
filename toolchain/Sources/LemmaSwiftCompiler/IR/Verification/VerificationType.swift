// The type vocabulary of the verification IR, the last stage before rendering. Deliberately
// narrower than `SemanticType`: by this point a type is only ever printed, never looked up,
// so `named` carries a resolved name and nothing downstream consults a symbol table again.

/// Every type a lowered program can mention.
public indirect enum VerificationType: Codable, Equatable, Sendable {
  case void
  case boolean
  case boundedInteger(bits: Int, signed: Bool)
  case optional(VerificationType)
  case sequence(VerificationType)
  case named(String)
}
