// The type lattice the resolver works in: the small, decidable subset of Swift that
// LemmaSwift can verify. `resolve` maps raw type spellings onto these cases and rejects
// everything else; `lower` maps them one-for-one onto `VerificationType`.

/// A resolved type. `boundedInteger` keeps the width and signedness because overflow
/// checking downstream depends on both.
public indirect enum SemanticType: Codable, Equatable, Sendable {
  case void
  case boolean
  case boundedInteger(bits: Int, signed: Bool)
  /// An unconstrained generic parameter owned by the current callable. It remains opaque:
  /// resolution may move values of this type through containers, but it cannot invent scalar
  /// operations for a type whose Swift semantics are unknown.
  case genericParameter(String)
  case optional(SemanticType)
  case sequence(SemanticType)
  /// Swift's `String`, admitted only over ASCII — see the backend's obligation for why.
  case string
  /// A single ASCII character. Distinct from a bounded integer: it carries the admission
  /// predicate for text, not an integer range.
  case character
  case dictionary(key: SemanticType, value: SemanticType)
  case set(element: SemanticType)
  case nominal(symbolID: String)

  public static let swiftInt = SemanticType.boundedInteger(bits: 64, signed: true)
  public static let swiftUInt8 = SemanticType.boundedInteger(bits: 8, signed: false)

  /// The spelling used in diagnostic messages, so it must read back as the Swift type a
  /// source author would have written.
  public var displayName: String {
    switch self {
    case .void: "Void"
    case .genericParameter(let name): name
    case .string: "String"
    case .character: "Character"
    case .dictionary(let key, let value): "[\(key.displayName): \(value.displayName)]"
    case .set(let element): "Set<\(element.displayName)>"
    case .boolean: "Bool"
    case .boundedInteger(bits: 64, signed: true): "Int"
    case .boundedInteger(bits: 8, signed: false): "UInt8"
    case .boundedInteger(let bits, let signed): "\(signed ? "Int" : "UInt")\(bits)"
    case .optional(let wrapped): "\(wrapped.displayName)?"
    case .sequence(let element): "[\(element.displayName)]"
    case .nominal(let symbolID): symbolID
    }
  }

  public var isInteger: Bool {
    if case .boundedInteger = self { return true }
    return false
  }
}

extension SemanticType {
  /// Whether `.count` means something here. A string qualifies because the subset admits only
  /// ASCII strings, where grapheme count and code-unit count are the same number.
  var isCountable: Bool {
    switch self {
    case .sequence, .string: true
    // A dictionary and a set have a count in Swift, but neither is admitted yet; they answer
    // false until their feature lands rather than claiming an operation nothing emits.
    case .void, .boolean, .boundedInteger, .genericParameter, .optional, .nominal, .character,
      .dictionary, .set:
      false
    }
  }

}
