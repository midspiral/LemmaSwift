enum CallableOwnerIssue: Int { case unprovenExtension, unsupportedNominal, genericNominal }

enum CallableOwnerRules {
  static func issues(in bundle: RawExtractionBundle) -> [String: CallableOwnerIssue] {
    let declarations = bundle.files.flatMap(\.declarations)
    var scopes: [String: CallableOwnerIssue] = [:]
    for declaration in declarations where declaration.nominalSignature?.genericParameters.isEmpty == false {
      merge(.genericNominal, declaration.symbolID, into: &scopes)
    }
    for declaration in declarations where [.class, .actor, .protocol].contains(declaration.kind) {
      merge(.unsupportedNominal, declaration.symbolID, into: &scopes)
    }
    propagate(declarations, into: &scopes)

    let nominals = Dictionary(
      grouping: declarations.filter {
        [.structure, .enumeration, .class, .actor, .protocol].contains($0.kind) && !$0.isConditionallyCompiled
      }, by: \.qualifiedName)
    for ext in declarations where ext.kind == .extension {
      let targets = nominals[ext.qualifiedName] ?? []
      let issue: CallableOwnerIssue?
      if targets.contains(where: { scopes[$0.symbolID] == .genericNominal }) {
        issue = .genericNominal
      } else if targets.contains(where: { [.class, .actor, .protocol].contains($0.kind) }) {
        issue = .unsupportedNominal
      } else {
        issue = targets.isEmpty ? .unprovenExtension : nil
      }
      if let issue { merge(issue, ext.symbolID, into: &scopes) }
    }
    propagate(declarations, into: &scopes)

    let concreteProtocols = Set(
      declarations.compactMap { declaration -> String? in
        guard declaration.kind == .protocol, !declaration.isConditionallyCompiled,
          declaration.nominalSignature?.genericParameters.isEmpty == true,
          declaration.nominalSignature?.inheritedTypes.isEmpty == true
        else { return nil }
        return declaration.symbolID
      })
    return declarations.reduce(into: [:]) { result, declaration in
      guard declaration.callableSignature != nil, let issue = scopes[declaration.symbolID] else { return }
      let trustedProtocol =
        issue == .unsupportedNominal && declaration.kind == .protocolRequirement && declaration.selection == .external
        && declaration.callableSignature?.effects.isStatic == true && !usesProtocolSelf(declaration)
        && declaration.parentSymbolID.map(concreteProtocols.contains) == true
      if !trustedProtocol { merge(issue, declaration.symbolID, into: &result) }
    }
  }

  static func validate(_ declaration: RawDeclaration, issues: [String: CallableOwnerIssue], sink: DiagnosticSink)
    -> Bool
  {
    guard let issue = issues[declaration.symbolID] else { return true }
    let diagnostic: (String, String) =
      switch issue {
      case .genericNominal:
        (
          "semantic.generics.unsupported-owner",
          "Selected callable '\(declaration.qualifiedName)' inherits generic parameters from an "
            + "enclosing nominal; generic verification currently supports free functions only."
        )
      case .unprovenExtension:
        (
          "semantic.generics.unproven-extension-owner",
          "Selected callable '\(declaration.qualifiedName)' belongs to an extension whose target "
            + "is not a same-module non-generic struct or enum; its implicit generic scope cannot " + "be verified."
        )
      case .unsupportedNominal:
        (
          "semantic.owner.unsupported-nominal",
          "Selected callable '\(declaration.qualifiedName)' inherits class, actor, or protocol owner "
            + "semantics; only struct and enum owners have a verification model."
        )
      }
    return sink.fail(code: diagnostic.0, message: diagnostic.1, span: declaration.span)
  }

  private static func propagate(_ declarations: [RawDeclaration], into scopes: inout [String: CallableOwnerIssue]) {
    var changed = true
    while changed {
      changed = false
      for declaration in declarations {
        guard let parent = declaration.parentSymbolID, let issue = scopes[parent],
          let inherited = inherited(issue, by: declaration)
        else { continue }
        changed = merge(inherited, declaration.symbolID, into: &scopes) || changed
      }
    }
  }

  private static func inherited(_ issue: CallableOwnerIssue, by declaration: RawDeclaration) -> CallableOwnerIssue? {
    let concreteValueBoundary =
      issue == .unsupportedNominal && [.structure, .enumeration, .protocol].contains(declaration.kind)
      && declaration.nominalSignature?.genericParameters.isEmpty == true
    return concreteValueBoundary ? nil : issue
  }

  @discardableResult private static func merge(
    _ issue: CallableOwnerIssue, _ symbolID: String, into issues: inout [String: CallableOwnerIssue]
  ) -> Bool {
    guard (issues[symbolID]?.rawValue ?? -1) < issue.rawValue else { return false }
    issues[symbolID] = issue
    return true
  }

  private static func usesProtocolSelf(_ declaration: RawDeclaration) -> Bool {
    guard let signature = declaration.callableSignature else { return false }
    let types =
      signature.parameters.map(\.type) + [signature.returnType] + [signature.effects.thrownType].compactMap { $0 }
    return types.contains { $0.namedTypeRoots.contains("Self") }
  }
}

extension RawTypeReference {
  fileprivate var namedTypeRoots: Set<String> {
    var roots = Set(children.flatMap(\.namedTypeRoots))
    if kind == .named, let root = DottedName.root(of: name ?? spelling) { roots.insert(root) }
    return roots
  }
}
