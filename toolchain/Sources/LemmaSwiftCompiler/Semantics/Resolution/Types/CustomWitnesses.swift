/// Fails closed when a local type may have non-structural equality or hashing witnesses.
struct CustomWitnesses {
  static let markerConformances: Set<String> = ["Equatable", "Hashable", "Sendable", "Codable", "CaseIterable"]
  private static let enumRawTypes: Set<String> = ["Int", "UInt8", "String"]
  let declarations: [RawDeclaration]
  let bindings: CompilerBindingIndex

  func equalityIssue(for nominal: RawDeclaration) -> String? {
    if let conformance = foreignConformance(of: nominal) {
      return "conforms to '\(conformance)', which may supply an equality or hash witness"
    }
    return declarations.contains { $0.name == "==" && applies($0, to: nominal) } ? "declares its own '=='" : nil
  }

  func hashingIssue(for nominal: RawDeclaration) -> String? {
    declarations.contains { ($0.name == "hash" || $0.name == "hashValue") && applies($0, to: nominal) }
      ? "declares its own 'hash(into:)' or 'hashValue'" : nil
  }

  private func foreignConformance(of nominal: RawDeclaration) -> String? {
    let allowed = Self.markerConformances.union(nominal.kind == .enumeration ? Self.enumRawTypes : [])
    for clause in declarations where clause.symbolID == nominal.symbolID || extends(clause, nominal) {
      for inherited in clause.nominalSignature?.inheritedTypes ?? [] {
        let spelling = inherited.name ?? inherited.spelling
        let bare = spelling.hasPrefix("Swift.") ? String(spelling.dropFirst(6)) : spelling
        if !allowed.contains(bare) { return spelling }
      }
    }
    return nil
  }

  private func applies(_ witness: RawDeclaration, to nominal: RawDeclaration) -> Bool {
    if witness.name == "==", let signature = witness.callableSignature {
      if !signature.genericParameters.isEmpty { return true }
      if signature.parameters.contains(where: {
        resolvedType($0.type.name ?? $0.type.spelling, from: witness.symbolID, span: $0.span) == nominal.symbolID
      }) {
        return true
      }
    }
    guard let parentID = witness.parentSymbolID else { return false }
    if parentID == nominal.symbolID { return true }
    guard let parent = declarations.first(where: { $0.symbolID == parentID }) else { return false }
    return extends(parent, nominal)
  }

  private func extends(_ declaration: RawDeclaration, _ nominal: RawDeclaration) -> Bool {
    guard declaration.kind == .extension else { return false }
    guard let target = resolvedType(declaration.name, from: declaration.symbolID, span: declaration.span) else {
      return true
    }
    return target == nominal.symbolID
  }

  private func resolvedType(_ spelling: String, from symbolID: String, span: SourceSpan) -> String? {
    var name = spelling
    var location = span
    for _ in 0..<8 {
      let target: RawDeclaration?
      if let specification = bindings.specificationDeclaration(
        named: name, from: symbolID, typeOnly: true, at: location)
      {
        target = specification
      } else if case .declaration(let compilerTarget) = bindings.lookup(at: location, purpose: .type, writtenName: name)
      {
        target = compilerTarget
      } else {
        target = nil
      }
      guard let target else { return nil }
      guard target.kind == .typeAlias else { return target.symbolID }
      guard let alias = target.nominalSignature?.inheritedTypes.first?.name else { return nil }
      name = alias
      location = target.span
    }
    return nil
  }
}
