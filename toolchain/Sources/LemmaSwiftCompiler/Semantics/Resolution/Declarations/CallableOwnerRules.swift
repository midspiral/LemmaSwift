// Decides whether a callable's enclosing declaration can contribute implicit generic names.
// This analysis runs on the complete Raw bundle because reachability may retain a selected static
// method without retaining the nominal or extension that establishes its Swift lexical scope.

enum CallableOwnerIssue: Int {
  case unprovenExtension
  case unsupportedNominal
  case genericNominal
}

enum CallableOwnerRules {
  static func issues(in rawBundle: RawExtractionBundle) -> [String: CallableOwnerIssue] {
    let declarations = rawBundle.files.flatMap(\.declarations)
    var scopedDeclarations: [String: CallableOwnerIssue] = [:]

    for declaration in declarations
    where declaration.nominalSignature?.genericParameters.isEmpty == false {
      merge(.genericNominal, for: declaration.symbolID, into: &scopedDeclarations)
    }
    for declaration in declarations
    where declaration.kind == .class || declaration.kind == .actor
      || declaration.kind == .protocol
    {
      merge(.unsupportedNominal, for: declaration.symbolID, into: &scopedDeclarations)
    }
    propagateScopes(through: declarations, into: &scopedDeclarations)

    let declaredNominals = Dictionary(
      grouping: declarations.filter {
        isNominalDeclaration($0.kind) && !$0.isConditionallyCompiled
      },
      by: \.qualifiedName
    )
    for declaration in declarations where declaration.kind == .extension {
      let candidates = declaredNominals[declaration.qualifiedName] ?? []
      let issue: CallableOwnerIssue?
      if candidates.contains(where: { scopedDeclarations[$0.symbolID] == .genericNominal }) {
        issue = .genericNominal
      } else if candidates.contains(where: {
        $0.kind == .class || $0.kind == .actor || $0.kind == .protocol
      }) {
        issue = .unsupportedNominal
      } else if candidates.isEmpty {
        issue = .unprovenExtension
      } else {
        issue = nil
      }
      if let issue {
        merge(issue, for: declaration.symbolID, into: &scopedDeclarations)
      }
    }
    propagateScopes(through: declarations, into: &scopedDeclarations)

    let concreteProtocolIDs = Set(
      declarations.compactMap { declaration -> String? in
        guard declaration.kind == .protocol, !declaration.isConditionallyCompiled,
          declaration.nominalSignature?.genericParameters.isEmpty == true,
          declaration.nominalSignature?.inheritedTypes.isEmpty == true
        else { return nil }
        return declaration.symbolID
      }
    )

    return declarations.reduce(into: [:]) { result, declaration in
      guard declaration.callableSignature != nil,
        let issue = scopedDeclarations[declaration.symbolID]
      else { return }
      // A concrete bodyless protocol requirement is the explicit trust boundary. Executable
      // protocol members and generic requirements remain owner-ineligible.
      if issue == .unsupportedNominal, declaration.kind == .protocolRequirement,
        declaration.selection == .external,
        declaration.callableSignature?.effects.isStatic == true,
        !usesProtocolSelf(declaration),
        declaration.parentSymbolID.map(concreteProtocolIDs.contains) == true
      {
        return
      }
      merge(issue, for: declaration.symbolID, into: &result)
    }
  }

  static func validate(
    _ declaration: RawDeclaration,
    issues: [String: CallableOwnerIssue],
    sink: DiagnosticSink
  ) -> Bool {
    guard let issue = issues[declaration.symbolID] else { return true }
    switch issue {
    case .genericNominal:
      sink.diagnostic(
        code: "semantic.generics.unsupported-owner",
        message:
          "Selected callable '\(declaration.qualifiedName)' inherits generic parameters from "
          + "an enclosing nominal; generic verification currently supports free functions only.",
        span: declaration.span
      )
    case .unprovenExtension:
      sink.diagnostic(
        code: "semantic.generics.unproven-extension-owner",
        message:
          "Selected callable '\(declaration.qualifiedName)' belongs to an extension whose "
          + "target is not a same-module non-generic struct or enum; its implicit generic scope "
          + "cannot be verified.",
        span: declaration.span
      )
    case .unsupportedNominal:
      sink.diagnostic(
        code: "semantic.owner.unsupported-nominal",
        message:
          "Selected callable '\(declaration.qualifiedName)' inherits class, actor, or protocol owner "
          + "semantics; only struct and enum owners have a verification model.",
        span: declaration.span
      )
    }
    return false
  }

  private static func propagateScopes(
    through declarations: [RawDeclaration],
    into scopes: inout [String: CallableOwnerIssue]
  ) {
    var changed = true
    while changed {
      changed = false
      for declaration in declarations {
        guard let parent = declaration.parentSymbolID, let issue = scopes[parent] else { continue }
        guard let inherited = inheritedIssue(issue, by: declaration) else { continue }
        changed = merge(inherited, for: declaration.symbolID, into: &scopes) || changed
      }
    }
  }

  /// A nested value type or concrete protocol has its own owner semantics, so a non-generic class
  /// boundary stops there. Generic scope is different: Swift's nested declaration still depends
  /// on the outer type arguments, and that issue must continue through every descendant.
  private static func inheritedIssue(
    _ issue: CallableOwnerIssue,
    by declaration: RawDeclaration
  ) -> CallableOwnerIssue? {
    guard issue == .unsupportedNominal,
      declaration.kind == .structure || declaration.kind == .enumeration
        || declaration.kind == .protocol,
      declaration.nominalSignature?.genericParameters.isEmpty == true
    else { return issue }
    return nil
  }

  @discardableResult
  private static func merge(
    _ issue: CallableOwnerIssue,
    for symbolID: String,
    into issues: inout [String: CallableOwnerIssue]
  ) -> Bool {
    guard (issues[symbolID]?.rawValue ?? -1) < issue.rawValue else { return false }
    issues[symbolID] = issue
    return true
  }

  private static func isNominalDeclaration(_ kind: RawDeclarationKind) -> Bool {
    kind == .structure || kind == .enumeration || kind == .class || kind == .actor
      || kind == .protocol
  }

  private static func usesProtocolSelf(_ declaration: RawDeclaration) -> Bool {
    guard let signature = declaration.callableSignature else { return false }
    let types =
      signature.parameters.map(\.type) + [signature.returnType]
      + [signature.effects.thrownType].compactMap { $0 }
    return types.contains { type in
      type.namedTypeRoots.contains("Self")
    }
  }
}

extension RawTypeReference {
  fileprivate var namedTypeRoots: Set<String> {
    var roots = Set(children.flatMap(\.namedTypeRoots))
    if kind == .named, let root = DottedName.root(of: name ?? spelling) { roots.insert(root) }
    return roots
  }
}
