// Whether Dafny's `==` faithfully models Swift's for a given type.
//
// Dafny compares datatypes, sequences and optionals structurally. Swift compares them with
// whatever `Equatable` conformance the author wrote — synthesised conformance is structural, but a
// custom `==` can mean anything, and a struct that ignores one of its fields is equal in Swift to
// a value Dafny considers different. Emitting `==` in that case proves things about the program
// that are not true of it, so the comparison is refused instead.

/// Verdict for one type, carrying the reason so a refusal can say which type spoiled it rather
/// than only naming the outermost one.
enum StructuralEqualityVerdict {
  case faithful
  case unfaithful(reason: String)

  var isFaithful: Bool {
    if case .faithful = self { return true }
    return false
  }
}

enum StructuralEquality {
  static func verdict(
    for type: SemanticType,
    nominals: NominalTable
  ) -> StructuralEqualityVerdict {
    switch type {
    case .boolean, .boundedInteger:
      return .faithful

    case .genericParameter(let name):
      return .unfaithful(
        reason:
          "generic parameter '\(name)' may use equality semantics that are not represented by "
          + "an unconstrained Dafny type"
      )

    case .character:
      // An admitted character is a single ASCII scalar, and comparing scalars is comparing values.
      return .faithful

    case .dictionary, .set:
      // Swift keys these on `Hashable`, which an author may define inconsistently with `==`, while
      // Dafny keys them structurally. Answered here rather than left for the Dictionary feature,
      // because a wrong answer would be silent.
      return .unfaithful(
        reason: "Swift hashes these with a conformance the author may define, which need not agree "
          + "with structural equality"
      )

    case .string:
      // Swift compares strings by canonical equivalence and Dafny by code units. The subset
      // admits strings only over ASCII, where those coincide — the restriction is already an
      // obligation on every string value, so equality is faithful under it.
      return .faithful

    case .sequence(let element), .optional(let element):
      return verdict(for: element, nominals: nominals)

    case .nominal(let symbolID):
      guard let nominal = nominals.type(of: symbolID) else {
        return .unfaithful(reason: "its type is not one this module declares")
      }
      if nominal.declaresCustomEquality {
        return .unfaithful(
          reason: "'\(nominal.qualifiedName)' declares its own '==', which may not compare every "
            + "field the way Dafny does"
        )
      }
      let components = nominal.fields + nominal.enumCases.flatMap(\.parameters)
      for field in components {
        if case .unfaithful(let reason) = verdict(for: field.type, nominals: nominals) {
          return .unfaithful(reason: "its field '\(field.localName)' cannot be compared: \(reason)")
        }
      }
      return .faithful

    case .void:
      return .unfaithful(reason: "Void has no values to compare")
    }
  }
}
