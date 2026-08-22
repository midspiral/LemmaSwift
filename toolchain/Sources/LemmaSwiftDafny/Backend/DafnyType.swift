// How a verification type is spelled in Dafny, and what has to be proved about a value of that
// type. Both integer profiles spell Swift integers as `int`; swiftChecked additionally derives
// range obligations at every reachable integer position, while mathematical mode omits them.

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

  /// 2^bits, one beyond the unsigned range. The 64-bit value does not fit in UInt64, so it is
  /// kept as decimal text for the Dafny source just like the signed bounds above.
  var modulus: String {
    bits >= 64 ? "18446744073709551616" : String(UInt64(1) << UInt64(bits))
  }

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
  /// `known` is the set of user-defined types this module declares. A named type outside it has
  /// no datatype to refer to — `String` is the common case — and is refused rather than spelled
  /// as a Dafny type that would mean something else.
  static func spelling(of type: VerificationType, known: Set<String> = []) -> String? {
    switch type {
    case .boolean: "bool"
    case .boundedInteger: "int"
    case .sequence(let element): spelling(of: element, known: known).map { "seq<\($0)>" }
    case .optional(let wrapped): spelling(of: wrapped, known: known).map { "Option<\($0)>" }
    case .string: "string"
    case .character: "char"
    case .dictionary, .set: nil
    case .named(let name): known.contains(name) ? DafnyIdentifier.mangled(name) : nil
    case .void: nil
    }
  }

  /// Every place inside a value where a semantic restriction has to be restated in Dafny, as the
  /// expression that reaches it. Integer and length bounds are included only in swiftChecked;
  /// restrictions unrelated to overflow, such as the ASCII string model, apply in both profiles.
  ///
  /// This exists as one enumeration rather than as a formula built per type form, because the
  /// same gap appeared three times while this backend was written: a sequence's length, a
  /// struct's fields, and elements reached through both. Each time the obligation simply
  /// vanished at a type boundary and Dafny — not review — caught it. Deriving the formula from
  /// this one traversal means there is no second place to forget.
  ///
  /// The switch is exhaustive on purpose: a new type form will not compile until it says what
  /// bounds, if any, a value of it carries.
  static func integerPositions(
    of type: VerificationType,
    about subject: String,
    datatypes: [String: [VerificationParameter]] = [:],
    integerModel: VerificationIntegerModel,
    depth: Int = 0
  ) -> [String] {
    switch type {
    case .boundedInteger(let bits, let signed):
      guard integerModel == .swiftChecked else { return [] }
      return ["In\(DafnyIntegerType(bits: bits, isSigned: signed).name)(\(subject))"]

    case .sequence(let element):
      // A Swift array's `count` is an `Int`, so its length is bounded; Dafny's `|s|` is an
      // unbounded nat and `count` would otherwise be unrepresentable.
      //
      // The binder is numbered by depth. Sharing one name let an inner quantifier shadow an outer
      // one, so `[[Int]]` constrained `rows[i][i]` — the diagonal — and left every other element
      // unbounded.
      let binder = "lemmaIndex\(depth)"
      let elementPositions = integerPositions(
        of: element,
        about: "SeqIndex(\(subject), \(binder))",
        datatypes: datatypes,
        integerModel: integerModel,
        depth: depth + 1
      )
      let quantified = elementPositions.map {
        "forall \(binder) :: 0 <= \(binder) < |\(subject)| ==> \($0)"
      }
      let lengthBound = integerModel == .swiftChecked ? ["InInt64(|\(subject)|)"] : []
      return lengthBound + quantified

    case .optional(let wrapped):
      return integerPositions(
        of: wrapped,
        about: "\(subject).value",
        datatypes: datatypes,
        integerModel: integerModel,
        depth: depth
      ).map { "\(subject).Some? ==> \($0)" }

    case .named(let name):
      // A Dafny datatype's fields are unbounded while a Swift struct's are not, so the bounds
      // have to cross the type boundary explicitly.
      return (datatypes[name] ?? []).flatMap {
        integerPositions(
          of: $0.type,
          about: "\(subject).\($0.name)",
          datatypes: datatypes,
          integerModel: integerModel,
          depth: depth
        )
      }

    case .string:
      // Dafny's `string` is a sequence of characters; Swift's `String` is a sequence of grapheme
      // clusters compared by canonical equivalence. Those agree exactly on ASCII, so the model is
      // faithful there and nowhere else — and that restriction is stated as an obligation the
      // caller must discharge rather than assumed silently. Over ASCII, `count`, scalar count and
      // code-unit count all coincide, which is what makes `|s|` the right meaning for `.count`.
      //
      // Carriage return is excluded, not merely non-ASCII characters. CR-LF is ONE Swift
      // Character and TWO Dafny chars while both scalars are ASCII, so admitting it would make
      // `s.count == |s|` false for a string the obligation accepted.
      let binder = "lemmaIndex\(depth)"
      let lengthBound = integerModel == .swiftChecked ? ["InInt64(|\(subject)|)"] : []
      return lengthBound + [
        "forall \(binder) :: 0 <= \(binder) < |\(subject)| ==> "
          + "\(subject)[\(binder)] as int < 128 && \(subject)[\(binder)] as int != 13"
      ]

    case .character:
      // The same ASCII-and-not-CR restriction a string's elements carry, stated about the value.
      return ["\(subject) as int < 128 && \(subject) as int != 13"]

    case .dictionary, .set:
      // No obligation yet, because nothing can construct one. When the feature lands this must
      // reach the keys, the values and the count — the compiler will ask again here.
      return []

    case .boolean, .void:
      return []
    }
  }

  /// The obligations of `integerPositions`, as one Dafny formula. Nil when a value of this type
  /// carries no bounds at all.
  static func rangeObligation(
    for type: VerificationType,
    about subject: String,
    datatypes: [String: [VerificationParameter]] = [:],
    integerModel: VerificationIntegerModel
  ) -> String? {
    let positions = integerPositions(
      of: type,
      about: subject,
      datatypes: datatypes,
      integerModel: integerModel
    )
    // A Dafny quantifier extends as far right as possible. Without one pair of parentheses per
    // position, `lengthBound && forall i :: elementBound && siblingFieldBound` places the sibling
    // field inside the quantifier. For an empty sequence that silently drops the sibling's Swift
    // range obligation altogether.
    return positions.isEmpty ? nil : positions.map { "(\($0))" }.joined(separator: " && ")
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
    case .string: "String"
    case .character: "Character"
    case .dictionary: "Dictionary"
    case .set: "Set"
    case .named(let name): name
    }
  }
}

extension DafnyType {
  /// Every bounded integer type mentioned anywhere inside a type, so the prelude can define the
  /// range predicates a signature's obligations will refer to.
  static func integerTypes(
    in type: VerificationType,
    datatypes: [String: [VerificationParameter]] = [:]
  ) -> Set<DafnyIntegerType> {
    switch type {
    case .boundedInteger(let bits, let signed):
      [DafnyIntegerType(bits: bits, isSigned: signed)]
    case .sequence(let element):
      // Int64 is always needed for the length bound, whatever the elements are.
      integerTypes(in: element, datatypes: datatypes)
        .union([DafnyIntegerType(bits: 64, isSigned: true)])
    case .optional(let element):
      integerTypes(in: element, datatypes: datatypes)
    case .string:
      // The length bound is an Int64 obligation, so that predicate has to exist.
      [DafnyIntegerType(bits: 64, isSigned: true)]
    case .character, .dictionary, .set:
      []
    case .named(let name):
      // A struct's fields need their predicates defined too. `integerPositions` recurses here, so
      // without the same recursion a signature could name a predicate the prelude never emitted.
      (datatypes[name] ?? []).reduce(into: Set<DafnyIntegerType>()) {
        $0.formUnion(integerTypes(in: $1.type, datatypes: datatypes))
      }
    case .boolean, .void:
      []
    }
  }

  static func mentionsOptional(_ type: VerificationType) -> Bool {
    switch type {
    case .optional: true
    case .sequence(let element): mentionsOptional(element)
    case .boolean, .boundedInteger, .void, .named, .string, .character, .dictionary, .set:
      false
    }
  }

  /// Whether spelling this type's automatic range obligation uses `SeqIndex`, including through
  /// a user datatype. This is separate from integer discovery: `[Bool]` still uses a checked
  /// element representation if a later nested type obligation reaches it.
  static func mentionsSequence(
    _ type: VerificationType,
    datatypes: [String: [VerificationParameter]] = [:]
  ) -> Bool {
    switch type {
    case .sequence:
      true
    case .optional(let wrapped):
      mentionsSequence(wrapped, datatypes: datatypes)
    case .named(let name):
      (datatypes[name] ?? []).contains {
        mentionsSequence($0.type, datatypes: datatypes)
      }
    case .boolean, .boundedInteger, .void, .string, .character, .dictionary, .set:
      false
    }
  }
}
