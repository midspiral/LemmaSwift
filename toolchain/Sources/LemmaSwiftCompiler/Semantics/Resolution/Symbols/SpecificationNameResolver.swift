// Specifications are comments and therefore invisible to SourceKit. This resolver is deliberately
// limited to spans known to come from `//@` expressions; Swift body and signature names never
// fall back to it when compiler evidence is missing.

struct SpecificationNameResolver: Sendable {
  private let declaredQualifiedNames: Set<String>
  private let declaredTypeQualifiedNames: Set<String>
  private let lexicalScopesBySymbolID: [String: [String]]
  private let specificationSpans: [SourceSpan]

  init(in bundle: RawExtractionBundle) {
    let declarations = bundle.files.flatMap(\.declarations)
    declaredQualifiedNames = Set(declarations.map(\.qualifiedName))
    declaredTypeQualifiedNames = Set(
      declarations.compactMap { Self.introducesTypeName($0) ? $0.qualifiedName : nil })
    let declarationsBySymbolID = Dictionary(
      declarations.map { ($0.symbolID, $0) }, uniquingKeysWith: { first, _ in first })
    lexicalScopesBySymbolID = Dictionary(
      declarations.map {
        ($0.symbolID, Self.lexicalScopes(for: $0, declarationsBySymbolID: declarationsBySymbolID))
      },
      uniquingKeysWith: { first, _ in first }
    )
    specificationSpans = declarations.flatMap(Self.specificationSpans)
  }

  func contains(_ span: SourceSpan) -> Bool {
    specificationSpans.contains { candidate in
      candidate.file == span.file
        && candidate.start.utf8Offset <= span.start.utf8Offset
        && candidate.end.utf8Offset >= span.end.utf8Offset
    }
  }

  func lexicalTarget(for reference: String, from symbolID: String) -> String? {
    lexicalTarget(for: reference, from: symbolID, among: declaredQualifiedNames)
  }

  func lexicalTypeTarget(for reference: String, from symbolID: String) -> String? {
    lexicalTarget(for: reference, from: symbolID, among: declaredTypeQualifiedNames)
  }

  private func lexicalTarget(
    for reference: String,
    from symbolID: String,
    among declarations: Set<String>
  ) -> String? {
    let root = reference.split(separator: ".").first.map(String.init) ?? reference
    for scope in lexicalScopesBySymbolID[symbolID] ?? [""] {
      let target = scope.isEmpty ? reference : "\(scope).\(reference)"
      if declarations.contains(target) { return target }
      let rooted = scope.isEmpty ? root : "\(scope).\(root)"
      if reference.contains("."), declarations.contains(rooted) { return target }
    }
    return nil
  }

  private static func introducesTypeName(_ declaration: RawDeclaration) -> Bool {
    switch declaration.kind {
    case .structure, .enumeration, .protocol, .class, .actor, .typeAlias: true
    case .extension, .freeFunction, .staticMethod, .instanceMethod, .initializer,
      .computedProperty, .storedProperty, .enumCase, .protocolRequirement:
      false
    }
  }

  private static func lexicalScopes(
    for declaration: RawDeclaration,
    declarationsBySymbolID: [String: RawDeclaration]
  ) -> [String] {
    var scopes: [String] = []
    var parentSymbolID = declaration.parentSymbolID
    var visited: Set<String> = []
    while let symbolID = parentSymbolID, visited.insert(symbolID).inserted,
      let parent = declarationsBySymbolID[symbolID]
    {
      scopes.append(parent.qualifiedName)
      parentSymbolID = parent.parentSymbolID
    }
    scopes.append("")
    return scopes
  }

  private static func specificationSpans(in declaration: RawDeclaration) -> [SourceSpan] {
    declaration.annotations.map(\.span)
      + (declaration.body.statements ?? []).flatMap(specificationSpans)
  }

  private static func specificationSpans(in statement: ParsedStatement) -> [SourceSpan] {
    switch statement {
    case .proofStep(_, _, let span), .havoc(_, _, _, _, let span),
      .ghostBinding(_, _, _, _, let span), .ghostAssignment(_, _, let span),
      .reveal(_, let span):
      return [span]
    case .whileLoop(_, let invariants, let decreases, let body, _),
      .repeatLoop(let body, _, let invariants, let decreases, _):
      return invariants.map(\.span) + [decreases?.span].compactMap { $0 }
        + body.flatMap(specificationSpans)
    case .forLoop(_, _, let invariants, let decreases, let body, _):
      return invariants.map(\.span) + [decreases?.span].compactMap { $0 }
        + body.flatMap(specificationSpans)
    case .switchStatement(_, let cases, let defaultBody, _, _):
      return cases.flatMap { $0.body.flatMap(specificationSpans) }
        + (defaultBody ?? []).flatMap(specificationSpans)
    case .ifElse(_, let thenBody, let elseBody, _):
      return thenBody.flatMap(specificationSpans) + elseBody.flatMap(specificationSpans)
    case .local, .assignment, .subscriptAssignment, .throwStatement, .return, .expression:
      return []
    }
  }
}
