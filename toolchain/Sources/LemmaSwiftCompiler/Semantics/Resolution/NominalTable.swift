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
  /// The nominal declaration's own span, not its first field's. This is the position used when
  /// datatypes and callables are put back into their shared source order.
  let span: SourceSpan
  /// Predeclared names participate in type resolution before their fields are known. Only a
  /// complete entry may reach datatype emission.
  let isComplete: Bool
  /// True when `Type(field:...)` in verified code provably reaches memberwise construction:
  /// either no initializer is declared (the call reaches Swift's synthesized memberwise one), or
  /// every declared initializer that could own the call is nothing but the memberwise
  /// assignments. Treating any other initializer as a datatype constructor would silently ignore
  /// arbitrary executable code in it.
  let permitsStructuralConstruction: Bool
  /// Whether the type declares its own `==`. A custom conformance can compare anything at all,
  /// so structural equality stops being a faithful model of the program's.
  let declaresCustomEquality: Bool

  var isEnumeration: Bool { !enumCases.isEmpty }
}

final class NominalTable: @unchecked Sendable {
  private var byQualifiedName: [String: NominalType] = [:]
  private var bySymbolID: [String: NominalType] = [:]

  func register(_ types: [NominalType]) {
    for type in types {
      byQualifiedName[type.qualifiedName] = type
      bySymbolID[type.symbolID] = type
    }
  }

  /// Accepts the qualified spelling and the bare name, so `Point` resolves inside the module that
  /// declares it. Ambiguity is refused rather than guessed, as it is for callables.
  func lookup(_ name: String) -> NominalType? {
    if let exact = byQualifiedName[name] { return exact }
    let suffix = "." + name
    let matches = byQualifiedName.values.filter { $0.qualifiedName.hasSuffix(suffix) }
    return matches.count == 1 ? matches[0] : nil
  }

  /// The qualified name a symbol ID stands for, so a receiver's type can be turned back into the
  /// prefix its methods are declared under.
  func qualifiedName(of symbolID: String) -> String? {
    bySymbolID[symbolID]?.qualifiedName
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
