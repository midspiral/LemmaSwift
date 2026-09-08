// The user-defined types a signature or contract may name. Built from the nominal declarations
// the frontend collected, before any body resolves — the same shared-reference arrangement as the
// callable table, and for the same reason: the collaborators exist before the declarations do.

/// One user-defined type the subset admits: a struct or an enum, reduced to the
/// fields or constructors a prover needs.
struct NominalType: Sendable {
  let symbolID: String
  let qualifiedName: String
  let fields: [TypedParameter]
  /// Qualified constructor names for an enum. Empty for structs; reachable empty enums are
  /// rejected before a complete nominal reaches this table.
  let enumCases: [TypedEnumCase]
  /// The admitted integer backing type for a raw-value enum. Nil for structs and payload enums.
  let rawType: SemanticType?
  /// The nominal declaration's own span, not its first field's. This is the position used when
  /// datatypes and callables are put back into their shared source order.
  let span: SourceSpan
  /// Predeclared names participate in type resolution before their fields are known. Only a
  /// complete entry may reach datatype emission.
  let isComplete: Bool
  /// True only when initializer-set analysis proves that `Type(field:...)` cannot dispatch to
  /// behavior other than memberwise assignment. This includes overloads that accept the same
  /// call after defaulted or variadic parameters are omitted.
  let permitsStructuralConstruction: Bool
  /// Why the type's `==` may not be structural — its own operator, or a conformance that could
  /// supply one — or nil when the module's text shows it is the synthesized one. A custom
  /// conformance can compare anything at all, so structural equality stops being faithful.
  let customEqualityReason: String?

  var declaresCustomEquality: Bool { customEqualityReason != nil }

  var isEnumeration: Bool { !enumCases.isEmpty }

  var rawValueCases: [TypedRawEnumCase] {
    enumCases.compactMap { enumCase in
      guard let rawValue = enumCase.rawValue else { return nil }
      return TypedRawEnumCase(
        constructorQualifiedName: enumCase.qualifiedName,
        rawValue: rawValue
      )
    }
  }
}

final class NominalTable: @unchecked Sendable {
  private var bySymbolID: [String: NominalType] = [:]

  func register(_ types: [NominalType]) {
    for type in types {
      bySymbolID[type.symbolID] = type
    }
  }

  func type(of symbolID: String) -> NominalType? {
    bySymbolID[symbolID]
  }

  func field(_ name: String, of symbolID: String) -> TypedParameter? {
    bySymbolID[symbolID]?.fields.first { $0.localName == name }
  }

  func enumCase(_ name: String, of symbolID: String) -> TypedEnumCase? {
    bySymbolID[symbolID]?.enumCases.first {
      $0.qualifiedName.split(separator: ".").last.map(String.init) == name
    }
  }

  var all: [NominalType] {
    bySymbolID.values.filter(\.isComplete).sorted { $0.symbolID < $1.symbolID }
  }
}
