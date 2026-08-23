// The first resolve pass: decides which selected declarations are verifiable at all and
// gives each survivor a fully typed signature. Running it before any body is resolved is
// what lets the engine report every ineligible declaration instead of stopping at the first.
// The rules that reject a declaration live next door, in DeclarationEligibilityRules.swift.

struct FunctionSignatureResolver {
  let sink: DiagnosticSink
  let nominals: NominalTable
  let types: SemanticTypeResolver

  /// Files use a total, content-derived order. Within each file declarations follow their
  /// source positions, with content-derived tie breakers for malformed or synthetic Raw IR.
  func predeclareSelectedFunctions(
    in rawBundle: RawExtractionBundle
  ) -> [ResolvedFunctionSignature] {
    var results: [ResolvedFunctionSignature] = []
    for file in filesInDeterministicOrder(rawBundle) {
      for declaration in selectedDeclarationsInSourceOrder(file) {
        guard let signature = predeclare(declaration, in: file) else { continue }
        results.append(signature)
      }
    }
    return results
  }

  private func filesInDeterministicOrder(_ rawBundle: RawExtractionBundle) -> [RawSourceFile] {
    rawBundle.files.sorted { left, right in
      left.sourcePath == right.sourcePath
        ? left.sourceHash < right.sourceHash
        : left.sourcePath < right.sourcePath
    }
  }

  private func selectedDeclarationsInSourceOrder(_ file: RawSourceFile) -> [RawDeclaration] {
    file.declarations
      .sorted { left, right in
        if left.span.start.utf8Offset != right.span.start.utf8Offset {
          return left.span.start.utf8Offset < right.span.start.utf8Offset
        }
        if left.span.end.utf8Offset != right.span.end.utf8Offset {
          return left.span.end.utf8Offset < right.span.end.utf8Offset
        }
        return left.symbolID < right.symbolID
      }
      // Trusted declarations are predeclared alongside verified ones: a caller has to see
      // an extern's contract to discharge its preconditions.
      .filter { $0.selection == .selected || $0.selection == .external }
  }

  /// Nil means the declaration cannot carry a typed signature; every reason it failed has
  /// already been reported, including the reasons found after the first one.
  private func predeclare(
    _ declaration: RawDeclaration,
    in file: RawSourceFile
  ) -> ResolvedFunctionSignature? {
    guard let signature = verifiableSignature(of: declaration) else { return nil }
    guard validateDeclaration(declaration, signature: signature) else { return nil }
    // The parameter list is resolved before the return type so that both report, even when
    // the parameters have already failed.
    let refinements = integerRefinements(in: declaration)
    let parameters = resolveParameters(signature.parameters, refinements: refinements)
    guard let returnType = types.resolveType(signature.returnType, span: declaration.span) else { return nil }
    guard parameters.isComplete else { return nil }
    guard let receiver = receiverParameter(for: declaration) else { return nil }
    return ResolvedFunctionSignature(
      file: file,
      declaration: declaration,
      parameters: receiver + parameters.resolved,
      returnType: returnType,
      returnIntegerType: refinements["\\result"]?.type,
      integerRefinements: refinements
    )
  }

  /// An instance method's receiver, as an ordinary leading parameter named `self`. A prover has
  /// no notion of a receiver, so the method is verified as a function of the value it is called
  /// on — which is sound precisely because the subset admits only immutable structs.
  ///
  /// Returns an empty list for anything that is not an instance method, and nil when the
  /// enclosing type is not one the module declares, since then `self` could not be typed.
  private func receiverParameter(for declaration: RawDeclaration) -> [TypedParameter]? {
    // A protocol requirement is modelled as an abstract function of its parameters. It has no
    // verified struct to be a receiver, and its contract is about its arguments and result.
    guard declaration.kind != .protocolRequirement else { return [] }
    let carriesReceiver =
      declaration.kind == .instanceMethod
      || (declaration.kind == .computedProperty
        && declaration.callableSignature?.effects.isStatic == false)
    guard carriesReceiver else { return [] }
    let owner = declaration.qualifiedName.split(separator: ".").dropLast().joined(separator: ".")
    guard let nominal = nominals.lookup(owner) else {
      sink.diagnostic(
        code: "semantic.receiver.unsupported-type",
        message: "'\(owner)' is not a verified struct, so 'self' cannot be typed.",
        span: declaration.span
      )
      return nil
    }
    return [
      TypedParameter(
        externalName: nil,
        localName: "self",
        type: .nominal(symbolID: nominal.symbolID),
        span: declaration.span
      )
    ]
  }

  /// Nil when the declaration is not a shape the subset can verify at all: a kind outside
  /// free functions and static methods, or a declaration carrying no callable signature.
  private func verifiableSignature(of declaration: RawDeclaration) -> RawCallableSignature? {
    guard isSupportedCallableKind(declaration.kind) else {
      sink.diagnostic(
        code: "semantic.declaration.unsupported-kind",
        message: "Selected declaration kind '\(declaration.kind.rawValue)' is outside the pure scalar/sequence subset.",
        span: declaration.span
      )
      return nil
    }
    guard let signature = declaration.callableSignature else {
      sink.diagnostic(
        code: "semantic.signature.missing",
        message: "Selected declaration '\(declaration.qualifiedName)' has no callable signature.",
        span: declaration.span
      )
      return nil
    }
    return signature
  }

  private func isSupportedCallableKind(_ kind: RawDeclarationKind) -> Bool {
    kind == .freeFunction || kind == .staticMethod || kind == .instanceMethod
      || kind == .computedProperty
      // A protocol requirement is where a trusted declaration lives: it has a contract and no
      // body by construction, which is exactly the shape `//@ extern` describes.
      || kind == .protocolRequirement
  }

  /// Every parameter is visited even after one fails, so a declaration with several bad
  /// parameters reports all of them in one run.
  /// Rejects a parameter whose name the emitter would collide with. Checked here rather than at
  /// emission because the useful message names the Swift parameter, not the generated one.
  private func rejectReservedName(_ name: String, span: SourceSpan) -> Bool {
    guard ReservedNames.isReserved(name) else { return false }
    sink.diagnostic(
      code: "semantic.name.reserved", message: ReservedNames.message(for: name), span: span)
    return true
  }

  private func resolveParameters(
    _ parameters: [RawParameter],
    refinements: [String: RawTypeRefinement]
  ) -> ResolvedParameterList {
    var result = ResolvedParameterList()
    var names: Set<String> = []
    for parameter in parameters {
      if rejectReservedName(parameter.localName, span: parameter.span) {
        result.isComplete = false
        continue
      }
      guard names.insert(parameter.localName).inserted else {
        sink.diagnostic(
          code: "semantic.parameter.duplicate-name",
          message: "Parameter '\(parameter.localName)' appears more than once.",
          span: parameter.span
        )
        result.isComplete = false
        continue
      }
      guard let type = types.resolveType(parameter.type, span: parameter.span) else {
        result.isComplete = false
        continue
      }
      result.resolved.append(
        TypedParameter(
          externalName: parameter.externalName,
          localName: parameter.localName,
          type: type,
          integerType: refinements[parameter.localName]?.type,
          span: parameter.span
        )
      )
    }
    return result
  }

  /// Duplicate targets are already frontend errors. Keeping the first here lets resolution
  /// continue far enough to report unrelated semantic problems without allowing a later duplicate
  /// to change the type chosen for the declaration.
  private func integerRefinements(
    in declaration: RawDeclaration
  ) -> [String: RawTypeRefinement] {
    var refinements: [String: RawTypeRefinement] = [:]
    for refinement in declaration.annotations.compactMap(\.typeRefinement)
    where refinements[refinement.target] == nil {
      refinements[refinement.target] = refinement
    }
    return refinements
  }
}

/// A selected declaration that survived predeclaration, paired with the file it came from
/// so later stages can attribute the typed function to a source path and hash.
struct ResolvedFunctionSignature: Sendable {
  let file: RawSourceFile
  let declaration: RawDeclaration
  let parameters: [TypedParameter]
  let returnType: SemanticType
  let returnIntegerType: IntegerVerificationType?
  let integerRefinements: [String: RawTypeRefinement]
}

/// The outcome of typing a parameter list. `resolved` deliberately omits the parameters that
/// failed, so `isComplete` — not the count — is what says whether a signature can be built.
struct ResolvedParameterList {
  var resolved: [TypedParameter] = []
  var isComplete = true
}
