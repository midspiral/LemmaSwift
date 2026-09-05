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
    case .genericParameter(let name): DafnyIdentifier.mangled(name)
    case .sequence(let element): spelling(of: element, known: known).map { "seq<\($0)>" }
    case .optional(let wrapped): spelling(of: wrapped, known: known).map { "Option<\($0)>" }
    case .string: "string"
    case .character: "string"
    case .set(let element): spelling(of: element, known: known).map { "set<\($0)>" }
    case .dictionary(let key, let value):
      spelling(of: key, known: known).flatMap { keySpelling in
        spelling(of: value, known: known).map { "map<\(keySpelling), \($0)>" }
      }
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
    datatypeValidityPredicates: [String: String] = [:],
    integerModel: VerificationIntegerModel,
    textProfile: VerificationTextProfile
  ) -> [String] {
    integerPositions(
      of: type,
      about: subject,
      datatypes: datatypes,
      datatypeValidityPredicates: datatypeValidityPredicates,
      integerModel: integerModel,
      textProfile: textProfile,
      depth: 0,
      expandingDatatypes: []
    )
  }

  private static func integerPositions(
    of type: VerificationType,
    about subject: String,
    datatypes: [String: [VerificationParameter]],
    datatypeValidityPredicates: [String: String],
    integerModel: VerificationIntegerModel,
    textProfile: VerificationTextProfile,
    depth: Int,
    expandingDatatypes: Set<String>
  ) -> [String] {
    switch type {
    case .boundedInteger(let bits, let signed):
      guard integerModel == .swiftChecked else { return [] }
      return ["In\(DafnyIntegerType(bits: bits, isSigned: signed).name)(\(subject))"]

    case .genericParameter:
      // An unconstrained type parameter is opaque. Parametric code may preserve or rearrange its
      // values, but no concrete integer/text restriction can be invented at this declaration.
      return []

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
        about: "\(subject)[\(binder)]",
        datatypes: datatypes,
        datatypeValidityPredicates: datatypeValidityPredicates,
        integerModel: integerModel,
        textProfile: textProfile,
        depth: depth + 1,
        expandingDatatypes: expandingDatatypes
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
        datatypeValidityPredicates: datatypeValidityPredicates,
        integerModel: integerModel,
        textProfile: textProfile,
        depth: depth,
        expandingDatatypes: expandingDatatypes
      ).map { "\(subject).Some? ==> \($0)" }

    case .named(let name):
      // Recursive carriers cannot be flattened into a finite list of field paths. Their plan
      // supplies a named least predicate that recursively constrains every descendant instead.
      if let predicate = datatypeValidityPredicates[name] {
        return ["\(predicate)(\(subject))"]
      }
      // A recursive component with no semantic restriction needs no predicate. Stopping only
      // that constraint-free cycle is sound; the module planner assigns a predicate to every
      // recursive component that can reach an integer, length, string, or character obligation.
      guard !expandingDatatypes.contains(name) else { return [] }
      var nestedExpansion = expandingDatatypes
      nestedExpansion.insert(name)
      // A Dafny datatype's fields are unbounded while a Swift struct's are not, so the bounds
      // have to cross the type boundary explicitly.
      return (datatypes[name] ?? []).flatMap {
        integerPositions(
          of: $0.type,
          about: "\(subject).\($0.name)",
          datatypes: datatypes,
          datatypeValidityPredicates: datatypeValidityPredicates,
          integerModel: integerModel,
          textProfile: textProfile,
          depth: depth,
          expandingDatatypes: nestedExpansion
        )
      }

    case .string:
      // Dafny's `string` is a sequence of scalars; Swift's `String` is a sequence of grapheme
      // clusters compared by canonical equivalence. The text profile says which restriction, if
      // any, makes the model faithful, and it is stated as an obligation the caller must
      // discharge rather than assumed silently.
      switch textProfile {
      case .asciiNoCR:
        // Over ASCII, `count`, scalar count and code-unit count all coincide, which is what
        // makes `|s|` the right meaning for `.count`. Carriage return is excluded, not merely
        // non-ASCII characters: CR-LF is ONE Swift Character and TWO Dafny chars while both
        // scalars are ASCII, so admitting it would make `s.count == |s|` false for a string the
        // obligation accepted.
        let binder = "lemmaIndex\(depth)"
        let lengthBound = integerModel == .swiftChecked ? ["InInt64(|\(subject)|)"] : []
        return lengthBound + [
          "forall \(binder) :: 0 <= \(binder) < |\(subject)| ==> "
            + "\(subject)[\(binder)] as int < 128 && \(subject)[\(binder)] as int != 13"
        ]
      case .utf8Bytes, .unicodeNFC, .grapheme:
        // Every Swift String is a scalar sequence, so the domain needs no obligation. What
        // remains is the bound Swift's `Int` puts on `utf8.count` — which, being at least the
        // scalar count, bounds `|s|` as well.
        return integerModel == .swiftChecked ? ["InInt64(UTF8Length(\(subject)))"] : []
      }

    case .character:
      // A Swift Character is one extended grapheme cluster: a string the segmentation summary
      // reads as a single cluster. Only the grapheme profile admits the type; the other arms
      // keep the switch total with a fact true of any Character, never a claim of the model.
      switch textProfile {
      case .grapheme:
        let byteBound = integerModel == .swiftChecked ? ["InInt64(UTF8Length(\(subject)))"] : []
        return byteBound + ["|Clusters(\(subject))| == 1"]
      case .asciiNoCR:
        return [
          "|\(subject)| == 1",
          "\(subject)[0] as int < 128 && \(subject)[0] as int != 13",
        ]
      case .utf8Bytes, .unicodeNFC:
        return ["|\(subject)| >= 1"]
      }

    case .set(let element):
      // Like a sequence: the count is a Swift Int, and every member carries its own
      // restrictions, quantified by membership rather than by index.
      let binder = "lemmaMember\(depth)"
      let elementPositions = integerPositions(
        of: element,
        about: binder,
        datatypes: datatypes,
        datatypeValidityPredicates: datatypeValidityPredicates,
        integerModel: integerModel,
        textProfile: textProfile,
        depth: depth + 1,
        expandingDatatypes: expandingDatatypes
      )
      let quantified = elementPositions.map {
        "forall \(binder) :: \(binder) in \(subject) ==> \($0)"
      }
      let lengthBound = integerModel == .swiftChecked ? ["InInt64(|\(subject)|)"] : []
      return lengthBound + quantified

    case .dictionary(let key, let value):
      let binder = "lemmaKey\(depth)"
      let keyPositions = integerPositions(
        of: key,
        about: binder,
        datatypes: datatypes,
        datatypeValidityPredicates: datatypeValidityPredicates,
        integerModel: integerModel,
        textProfile: textProfile,
        depth: depth + 1,
        expandingDatatypes: expandingDatatypes
      )
      let valuePositions = integerPositions(
        of: value,
        about: "\(subject)[\(binder)]",
        datatypes: datatypes,
        datatypeValidityPredicates: datatypeValidityPredicates,
        integerModel: integerModel,
        textProfile: textProfile,
        depth: depth + 1,
        expandingDatatypes: expandingDatatypes
      )
      let quantified = (keyPositions + valuePositions).map {
        "forall \(binder) :: \(binder) in \(subject) ==> \($0)"
      }
      let lengthBound = integerModel == .swiftChecked ? ["InInt64(|\(subject)|)"] : []
      return lengthBound + quantified

    case .boolean, .void:
      return []
    }
  }

  /// The obligations of `integerPositions`, each as its own Dafny clause in traversal order.
  /// Keeping them separate avoids quantifier scope swallowing a later sibling obligation and
  /// matches the one-top-level-conjunct-per-clause shape used for authored specifications.
  static func rangeObligations(
    for type: VerificationType,
    about subject: String,
    datatypes: [String: [VerificationParameter]] = [:],
    datatypeValidityPredicates: [String: String] = [:],
    integerModel: VerificationIntegerModel,
    textProfile: VerificationTextProfile
  ) -> [String] {
    let positions = integerPositions(
      of: type,
      about: subject,
      datatypes: datatypes,
      datatypeValidityPredicates: datatypeValidityPredicates,
      integerModel: integerModel,
      textProfile: textProfile
    )
    return positions.map { "(\($0))" }
  }

  /// The checked-integer descriptor when this is a scalar bounded integer type.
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
    case .genericParameter(let name): name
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
    var expandedDatatypes = Set<String>()
    return integerTypes(
      in: type,
      datatypes: datatypes,
      expandedDatatypes: &expandedDatatypes
    )
  }

  private static func integerTypes(
    in type: VerificationType,
    datatypes: [String: [VerificationParameter]],
    expandedDatatypes: inout Set<String>
  ) -> Set<DafnyIntegerType> {
    switch type {
    case .boundedInteger(let bits, let signed):
      return [DafnyIntegerType(bits: bits, isSigned: signed)]

    case .genericParameter:
      return []
    case .sequence(let element):
      // Int64 is always needed for the length bound, whatever the elements are.
      return integerTypes(
        in: element,
        datatypes: datatypes,
        expandedDatatypes: &expandedDatatypes
      )
      .union([DafnyIntegerType(bits: 64, isSigned: true)])
    case .optional(let element):
      return integerTypes(
        in: element,
        datatypes: datatypes,
        expandedDatatypes: &expandedDatatypes
      )
    case .string:
      // The length bound is an Int64 obligation, so that predicate has to exist.
      return [DafnyIntegerType(bits: 64, isSigned: true)]
    case .character:
      // A cluster's byte length is bounded like a string's.
      return [DafnyIntegerType(bits: 64, isSigned: true)]
    case .set(let element):
      // Int64 for the count bound, plus whatever the members carry.
      return integerTypes(
        in: element, datatypes: datatypes, expandedDatatypes: &expandedDatatypes
      ).union([DafnyIntegerType(bits: 64, isSigned: true)])
    case .dictionary(let key, let value):
      return integerTypes(in: key, datatypes: datatypes, expandedDatatypes: &expandedDatatypes)
        .union(
          integerTypes(in: value, datatypes: datatypes, expandedDatatypes: &expandedDatatypes))
        .union([DafnyIntegerType(bits: 64, isSigned: true)])
    case .named(let name):
      // A struct's fields need their predicates defined too. `integerPositions` recurses here, so
      // without the same recursion a signature could name a predicate the prelude never emitted.
      guard expandedDatatypes.insert(name).inserted else { return [] }
      return (datatypes[name] ?? []).reduce(into: Set<DafnyIntegerType>()) {
        $0.formUnion(
          integerTypes(
            in: $1.type,
            datatypes: datatypes,
            expandedDatatypes: &expandedDatatypes
          )
        )
      }
    case .boolean, .void:
      return []
    }
  }

  /// Whether a value of this type carries a string anywhere a bound could be stated about it.
  static func mentionsString(_ type: VerificationType) -> Bool {
    switch type {
    case .string, .character: true
    case .optional(let wrapped): mentionsString(wrapped)
    case .sequence(let element), .set(let element): mentionsString(element)
    case .dictionary(let key, let value): mentionsString(key) || mentionsString(value)
    case .boolean, .boundedInteger, .genericParameter, .void, .named: false
    }
  }

  /// Whether a value of this type carries a Character, whose obligation names the segmentation
  /// summary.
  static func mentionsCharacter(_ type: VerificationType) -> Bool {
    switch type {
    case .character: true
    case .optional(let wrapped): mentionsCharacter(wrapped)
    case .sequence(let element), .set(let element): mentionsCharacter(element)
    case .dictionary(let key, let value): mentionsCharacter(key) || mentionsCharacter(value)
    case .boolean, .boundedInteger, .genericParameter, .void, .named, .string: false
    }
  }

  static func mentionsOptional(_ type: VerificationType) -> Bool {
    switch type {
    case .optional: true
    case .sequence(let element), .set(let element): mentionsOptional(element)
    case .dictionary(let key, let value): mentionsOptional(key) || mentionsOptional(value)
    case .boolean, .boundedInteger, .genericParameter, .void, .named, .string, .character:
      false
    }
  }
}
