// Hashable keys are admitted only when Swift and Dafny use the same structural identity.
struct HashableBoundary: Sendable {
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

  private func componentIssue(_ member: RawDeclaration) -> String? {
    let spellings =
      member.kind == .storedProperty
      ? [member.callableSignature?.returnType].compactMap { $0 }
      : (member.callableSignature?.parameters.map(\.type) ?? [])
    for spelling in spellings {
      guard let type = resolveTypeIfSupported(
        spelling, from: member.symbolID, span: member.span) else {
        return "stores '\(member.name)' of the unsupported type '\(spelling.spelling)'"
      }
      if let issue = hashableIssue(type) {
        return "stores '\(member.name)' of type '\(keyDescription(type))', which \(issue)"
      }
    }
    return nil
  }
}
