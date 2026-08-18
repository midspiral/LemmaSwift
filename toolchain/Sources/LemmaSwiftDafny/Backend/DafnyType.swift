// How a verification type is spelled in Dafny, and what has to be proved about a value of
// that type. Swift's fixed-width integers become Dafny's unbounded `int` plus an explicit
// range predicate, so every place a Swift program would trap becomes a proof obligation
// rather than silently wrapping.

import LemmaSwiftCompiler

/// A bounded Swift integer type, in the form the emitter needs to talk about it.
struct DafnyIntegerType: Hashable, Comparable {
  let bits: Int
  let isSigned: Bool

  /// `Int64`, `UInt8` — used to name the range predicate and the checked operators.
  var name: String { "\(isSigned ? "Int" : "UInt")\(bits)" }

  /// Bounds are printed as decimal text rather than computed in `Int`, because the widest
  /// type this models is exactly as wide as `Int`: computing its own maximum overflows.
  var minimum: String { isSigned ? "-\(signedMagnitude)" : "0" }
  var maximum: String { isSigned ? "\(signedMagnitude - 1)" : "\(unsignedMaximum)" }

  /// 2^(bits-1): the magnitude of the most negative value a signed type of this width holds.
  private var signedMagnitude: UInt64 { UInt64(1) << UInt64(bits - 1) }

  /// 2^bits - 1, computed without ever forming 2^64.
  private var unsignedMaximum: UInt64 {
    bits >= 64 ? UInt64.max : (UInt64(1) << UInt64(bits)) - 1
  }

  static func < (lhs: Self, rhs: Self) -> Bool {
    lhs.name < rhs.name
  }
}

enum DafnyType {
  /// The Dafny type a value is declared with. Bounded integers are all `int`; their bounds
  /// live in predicates instead, because Dafny's `int` is the type the arithmetic is in.
  static func spelling(of type: VerificationType) -> String? {
    switch type {
    case .boolean: "bool"
    case .boundedInteger: "int"
    case .void, .optional, .sequence, .named: nil
    }
  }

  /// Non-nil exactly when values of this type carry a range obligation.
  static func integer(_ type: VerificationType) -> DafnyIntegerType? {
    guard case .boundedInteger(let bits, let signed) = type else { return nil }
    return DafnyIntegerType(bits: bits, isSigned: signed)
  }

  /// How the IR spells the type in a diagnostic, when emission has to refuse it.
  static func description(of type: VerificationType) -> String {
    switch type {
    case .void: "Void"
    case .boolean: "Bool"
    case .boundedInteger(let bits, let signed): "\(signed ? "Int" : "UInt")\(bits)"
    case .optional(let wrapped): "\(description(of: wrapped))?"
    case .sequence(let element): "[\(description(of: element))]"
    case .named(let name): name
    }
  }
}
