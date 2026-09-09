// The declarations that make a local type's `==` or `Hashable` something other than the
// synthesized, structural one. Syntax-only extraction cannot see the witness the compiler
// selected, so anything that could be it is read as custom — the fail-closed direction:
//
// - a conformance beyond the closed marker set, on the declaration or an extension: the standard
//   library supplies `==` and `hash(into:)` to every `RawRepresentable` (by `rawValue`) and
//   defaults to `Strideable` and `OptionSet`, and a local protocol's extension can supply either,
//   so a conformance that cannot be shown witness-free is refused;
// - a member `==`, `hash(into:)`, or `hashValue` in the type's body or in an extension of it —
//   extensions resolved through compiler bindings so an alias is followed to its target, and an
//   extension whose target is not local (`extension Hashable`, or a type from elsewhere) counts
//   for every type;
// - a `==` whose parameters name the type, declared anywhere — Swift finds operators by global
//   lookup, so a static member of an unrelated type is a candidate too — with parameter types
//   resolved through compiler bindings so an alias names the type as well; or any generic `==`.

struct CustomWitnesses {
  /// Conformances known to bring no equality or hash witness of their own.
  static let markerConformances: Set<String> = [
    "Equatable", "Hashable", "Sendable", "Codable", "CaseIterable",
  ]
  private static let enumRawTypes: Set<String> = ["Int", "UInt8", "String"]

  let declarations: [RawDeclaration]
  let bindings: CompilerBindingIndex

  /// Why the type's `==` may not be structural, or nil when nothing in the module could make
  /// it so.
  func equalityIssue(for nominal: RawDeclaration) -> String? {
    if let conformance = foreignConformance(of: nominal) {
      return "conforms to '\(conformance)', which may supply an equality or hash witness"
    }
    if declarations.contains(where: { $0.name == "==" && applies($0, to: nominal) }) {
      return "declares its own '=='"
    }
    return nil
  }

  func hashingIssue(for nominal: RawDeclaration) -> String? {
    let custom = declarations.contains {
      ($0.name == "hash" || $0.name == "hashValue") && applies($0, to: nominal)
    }
    return custom ? "declares its own 'hash(into:)' or 'hashValue'" : nil
  }

  /// The first inherited type, on the declaration or an extension of it, that is neither a
  /// marker conformance nor, for an enum, its raw type.
  private func foreignConformance(of nominal: RawDeclaration) -> String? {
    let allowed =
      Self.markerConformances.union(nominal.kind == .enumeration ? Self.enumRawTypes : [])
    for clause in declarations where clause.symbolID == nominal.symbolID || extends(clause, nominal)
    {
      for inherited in clause.nominalSignature?.inheritedTypes ?? [] {
        let spelling = inherited.name ?? inherited.spelling
        let bare = spelling.hasPrefix("Swift.") ? String(spelling.dropFirst(6)) : spelling
        if !allowed.contains(bare) { return spelling }
      }
    }
    return nil
  }

  /// Whether a declaration named like a witness could be this type's: a `==` whose parameters
  /// name the type or is generic, wherever it is declared; or a member of the type or of an
  /// extension that extends it.
  private func applies(_ witness: RawDeclaration, to nominal: RawDeclaration) -> Bool {
    if witness.name == "==", let signature = witness.callableSignature {
      if !signature.genericParameters.isEmpty { return true }
      if signature.parameters.contains(where: {
        resolvedType(
          named: $0.type.name ?? $0.type.spelling,
          from: witness.symbolID,
          span: $0.span
        ) == nominal.symbolID
      }) {
        return true
      }
    }
    guard let parentID = witness.parentSymbolID else { return false }
    if parentID == nominal.symbolID { return true }
    guard let parent = declarations.first(where: { $0.symbolID == parentID }) else { return false }
    return extends(parent, nominal)
  }

  /// Whether an extension extends the nominal: its target, followed through any alias, is the
  /// nominal — or is nothing local at all, which fails closed.
  private func extends(_ declaration: RawDeclaration, _ nominal: RawDeclaration) -> Bool {
    guard declaration.kind == .extension else { return false }
    guard
      let target = resolvedType(
        named: declaration.name, from: declaration.symbolID, span: declaration.span)
    else {
      return true
    }
    return target == nominal.symbolID
  }

  /// The local type a spelling names from a scope, aliases followed; nil for anything not local.
  private func resolvedType(
    named spelling: String,
    from symbolID: String,
    span: SourceSpan
  ) -> String? {
    var name = spelling
    var location = span
    for _ in 0..<8 {
      let target: RawDeclaration?
      if let specification = bindings.specificationDeclaration(
        named: name, from: symbolID, typeOnly: true, at: location)
      {
        target = specification
      } else if case .declaration(let compilerTarget) = bindings.lookup(
        at: location, purpose: .type, writtenName: name)
      {
        target = compilerTarget
      } else {
        target = nil
      }
      guard let target else { return nil }
      guard target.kind == .typeAlias else { return target.symbolID }
      let alias = target
      guard let aliased = alias.nominalSignature?.inheritedTypes.first?.name else { return nil }
      name = aliased
      location = alias.span
    }
    return nil
  }
}
