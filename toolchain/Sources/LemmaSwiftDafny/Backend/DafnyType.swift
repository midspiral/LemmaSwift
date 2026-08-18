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
    case .sequence(let element): spelling(of: element).map { "seq<\($0)>" }
    case .optional(let wrapped): spelling(of: wrapped).map { "Option<\($0)>" }
    case .void, .named: nil
    }
  }

  /// The range obligation a value of this type carries, expressed about `subject`, or nil when the
  /// type constrains nothing. A sequence of bounded integers constrains every element, which is
  /// why this returns a quantified formula rather than a simple predicate call.
  static func rangeObligation(for type: VerificationType, about subject: String) -> String? {
    switch type {
    case .boundedInteger(let bits, let signed):
      "In\(DafnyIntegerType(bits: bits, isSigned: signed).name)(\(subject))"
    case .sequence(let element):
      // Two obligations. A Swift array's `count` is an `Int`, so its length is bounded — Dafny's
      // `|s|` is an unbounded nat and would otherwise make `count` unrepresentable. And every
      // element carries its own type's obligation.
      [
        "InInt64(|\(subject)|)",
        rangeObligation(for: element, about: "\(subject)[lemmaIndex]").map {
          "forall lemmaIndex :: 0 <= lemmaIndex < |\(subject)| ==> \($0)"
        },
      ]
      .compactMap { $0 }
      .joined(separator: " && ")
    case .optional(let wrapped):
      rangeObligation(for: wrapped, about: "\(subject).value").map {
        "\(subject).Some? ==> \($0)"
      }
    case .boolean, .void, .named:
      nil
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

extension DafnyType {
  /// Every bounded integer type mentioned anywhere inside a type, so the prelude can define the
  /// range predicates a signature's obligations will refer to.
  static func integerTypes(in type: VerificationType) -> Set<DafnyIntegerType> {
    switch type {
    case .boundedInteger(let bits, let signed):
      [DafnyIntegerType(bits: bits, isSigned: signed)]
    case .sequence(let element):
      // Int64 is always needed for the length bound, whatever the elements are.
      integerTypes(in: element).union([DafnyIntegerType(bits: 64, isSigned: true)])
    case .optional(let element):
      integerTypes(in: element)
    case .boolean, .void, .named:
      []
    }
  }

  static func mentionsOptional(_ type: VerificationType) -> Bool {
    switch type {
    case .optional: true
    case .sequence(let element): mentionsOptional(element)
    case .boolean, .boundedInteger, .void, .named: false
    }
  }
}
