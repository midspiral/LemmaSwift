// Whether a local struct or enum is a set element or dictionary key: its `Hashable` must be the
// synthesized, structural one, so Swift's key identity is Dafny's. The compiler-bound artifact of
// DESIGN_SWIFT_HASHABLE.md would say so directly; until it exists the rule reads the declaration
// boundary syntax-only extraction can see, the way generic declarations are admitted — closed
// world, fail closed. Every refusal names its reason.

/// The module-wide facts the rule reads: every declaration (a witness need not be reachable to
/// be Swift's choice), the imports outside the trusted two, and whether an attribute or macro
/// could have changed a stored shape or added a witness unseen.
struct HashableBoundary: Sendable {
  /// Modules whose operators cannot witness a local type's `==` once its conformances are
  /// limited to the marker set: the standard library's generic witnesses reach a local type
  /// only through a protocol it conforms to (`RawRepresentable`, `Strideable`, `OptionSet`),
  /// which `CustomWitnesses` refuses, and Foundation declares none over arbitrary values. Any
  /// other import could, and fails the closed-world premise.
  private static let trustedImports: Set<String> = ["Swift", "Foundation"]

  let declarations: [RawDeclaration]
  let foreignImports: [String]
  let hasPotentialMacros: Bool

  init(bundle: RawExtractionBundle) {
    declarations = bundle.files.flatMap(\.declarations)
    foreignImports = bundle.files.flatMap(\.imports)
      .map { String($0.path.split(separator: ".").first ?? "") }
      .filter { !Self.trustedImports.contains($0) }
    hasPotentialMacros = bundle.files.contains(where: \.hasPotentialDeclarationMacros)
  }
}

/// The types whose verdict is in progress, shared by every copy of the resolver, so a recursive
/// carrier — `Node` holding `[Node]` — is assumed a key while its own verdict is computed, the
/// way recursive carriers pass for equality.
final class KeyVisit: @unchecked Sendable {
  var inProgress: Set<String> = []
}

extension SemanticTypeResolver {
  func nominalKeyIssue(_ symbolID: String) -> String? {
    guard let nominal = boundary.declarations.first(where: { $0.symbolID == symbolID }),
      nominal.kind == .structure || nominal.kind == .enumeration
    else { return "is not a struct or enum this module declares" }
    guard keyVisit.inProgress.insert(symbolID).inserted else { return nil }
    defer { keyVisit.inProgress.remove(symbolID) }
    if !declaresHashable(nominal) { return "does not declare Hashable" }
    let witnesses = CustomWitnesses(declarations: boundary.declarations, bindings: bindings)
    if let issue = witnesses.equalityIssue(for: nominal) ?? witnesses.hashingIssue(for: nominal) {
      return issue
    }
    for member in components(of: nominal) {
      if let issue = componentIssue(member) { return issue }
    }
    if boundary.hasPotentialMacros {
      return "sits in a module with an attribute or declaration macro that syntax-only "
        + "extraction cannot expand"
    }
    if let module = boundary.foreignImports.first {
      return "sits in a module importing '\(module)', which could supply an operator witness"
    }
    return nil
  }

  /// A declared conformance on the type or on an extension of it in this module; a payload-free
  /// enum needs none, because Swift conforms it on its own.
  private func declaresHashable(_ nominal: RawDeclaration) -> Bool {
    let declared = boundary.declarations.contains { declaration in
      (declaration.symbolID == nominal.symbolID || extends(declaration, nominal))
        && (declaration.nominalSignature?.inheritedTypes.contains {
          guard
            case .external(let reference) = bindings.lookup(
              at: declaration.span,
              purpose: .type,
              writtenName: $0.name ?? $0.spelling
            )
          else { return false }
          return reference.usr == "s:SH"
        } ?? false)
    }
    return declared
      || (nominal.kind == .enumeration
        && components(of: nominal).allSatisfy { $0.callableSignature?.parameters.isEmpty ?? true })
  }

  private func extends(_ declaration: RawDeclaration, _ nominal: RawDeclaration) -> Bool {
    guard declaration.kind == .extension,
      case .declaration(let target) = bindings.lookup(
        at: declaration.span, purpose: .type, writtenName: declaration.name)
    else { return false }
    return target.symbolID == nominal.symbolID
  }

  private func components(of nominal: RawDeclaration) -> [RawDeclaration] {
    boundary.declarations.filter {
      $0.parentSymbolID == nominal.symbolID
        && ($0.kind == .storedProperty || $0.kind == .enumCase)
    }
  }

  /// A stored property or payload is a component of the synthesized conformance, and must be a
  /// key itself.
  private func componentIssue(_ member: RawDeclaration) -> String? {
    let spellings =
      member.kind == .storedProperty
      ? [member.callableSignature?.returnType].compactMap { $0 }
      : (member.callableSignature?.parameters.map(\.type) ?? [])
    for spelling in spellings {
      guard
        let type = resolveTypeIfSupported(
          spelling, from: member.symbolID, span: member.span)
      else {
        return "stores '\(member.name)' of the unsupported type '\(spelling.spelling)'"
      }
      if let issue = hashableIssue(type) {
        return "stores '\(member.name)' of type '\(keyDescription(type))', which \(issue)"
      }
    }
    return nil
  }
}
