// Resolves one predeclared signature into a typed function: parse the preserved Swift body,
// resolve its statements, then resolve the contract against the same parameter scope.
// It also defines the lexical scope both of those passes read and extend.

struct FunctionResolver {
  let sink: DiagnosticSink
  let statements: StatementResolver
  let contracts: ContractResolver

  func resolve(_ signature: ResolvedFunctionSignature) -> TypedFunction? {
    let declaration = signature.declaration
    let isTrusted = declaration.selection == .external
    let parameterScope = parameterBindings(for: signature)

    // A trusted callable has no body to resolve — that is what makes it trusted. Its contract
    // still resolves against the same parameter scope, because that contract is the whole of
    // what callers are allowed to assume.
    var typedBody: [TypedStatement] = []
    if !isTrusted {
      guard let parsedStatements = parseBody(of: declaration) else { return nil }
      typedBody = resolveBody(
        parsedStatements, signature: signature, parameterScope: parameterScope)
    }

    validateIntegerRefinements(signature, body: typedBody)

    guard let contract = resolveContract(of: declaration, signature: signature, parameterScope: parameterScope)
    else { return nil }
    return TypedFunction(
      symbolID: declaration.symbolID,
      qualifiedName: declaration.qualifiedName,
      parameters: signature.parameters,
      returnType: signature.returnType,
      returnIntegerType: signature.returnIntegerType,
      contract: contract,
      body: typedBody,
      forcePure: declaration.annotations.contains { $0.kind == .pure },
      isTrusted: isTrusted,
      sourcePath: signature.file.sourcePath,
      sourceHash: signature.file.sourceHash,
      span: declaration.span
    )
  }

  /// The body arrives already lowered by the frontend. A recorded lowering failure surfaces
  /// here — and only here — so unselected declarations may contain what the subset cannot
  /// express without costing a diagnostic.
  private func parseBody(of declaration: RawDeclaration) -> [ParsedStatement]? {
    if let statements = declaration.body.statements { return statements }
    if let failure = declaration.body.loweringFailure {
      sink.diagnostic(code: failure.code, message: failure.message, span: failure.span)
      return nil
    }
    sink.diagnostic(
      code: "semantic.body.missing-syntax",
      message: "The selected declaration has no preserved body syntax.",
      span: declaration.span
    )
    return nil
  }

  /// The scope both the body and the contract start from. Parameters are immutable: the
  /// subset has no `inout`, so no parameter can be assigned to.
  private func parameterBindings(for signature: ResolvedFunctionSignature) -> [String: LocalBinding] {
    var bindings: [String: LocalBinding] = [:]
    for parameter in signature.parameters {
      bindings[parameter.localName] = LocalBinding(
        type: parameter.type,
        isMutable: false,
        span: parameter.span
      )
    }
    return bindings
  }

  private func resolveBody(
    _ parsedStatements: [ParsedStatement],
    signature: ResolvedFunctionSignature,
    parameterScope: [String: LocalBinding]
  ) -> [TypedStatement] {
    var context = ExpressionContext(
      bindings: parameterScope,
      returnType: signature.returnType,
      permitsResult: false,
      inContract: false,
      integerRefinements: signature.integerRefinements.mapValues(\.type)
    )
    // Normalization is only meaningful on a body that resolved cleanly; running it after a
    // failure would pile speculative diagnostics on top of the real one.
    let bodyDiagnosticCount = sink.count
    let typedBody = statements.resolveStatements(parsedStatements, context: &context)
    guard sink.count == bodyDiagnosticCount else { return typedBody }
    return statements.normalizeBody(
      typedBody,
      returnType: signature.returnType,
      declaration: signature.declaration
    )
  }

  /// Built from the original parameter bindings, never from the body's context: locals
  /// declared inside the body are not in scope in a contract.
  private func resolveContract(
    of declaration: RawDeclaration,
    signature: ResolvedFunctionSignature,
    parameterScope: [String: LocalBinding]
  ) -> TypedContract? {
    var context = ExpressionContext(
      bindings: parameterScope,
      returnType: signature.returnType,
      permitsResult: false,
      inContract: true
    )
    return contracts.resolveContract(declaration.annotations, context: &context)
  }

  /// A refinement must name a real `Int` binding. It is never accepted and ignored: misspelling
  /// a local or attaching `nat` to a Bool would otherwise make the generated signature look more
  /// precise while proving nothing about the intended value.
  private func validateIntegerRefinements(
    _ signature: ResolvedFunctionSignature,
    body: [TypedStatement]
  ) {
    var bindings: [String: [(SemanticType, SourceSpan)]] = [:]
    for parameter in signature.parameters {
      bindings[parameter.localName, default: []].append((parameter.type, parameter.span))
    }
    bindings["\\result", default: []].append((signature.returnType, signature.declaration.span))
    collectLocalBindings(in: body, into: &bindings)

    for target in signature.integerRefinements.keys.sorted() {
      guard let matches = bindings[target], !matches.isEmpty else {
        sink.diagnostic(
          code: "semantic.type-refinement.unknown-target",
          message: "Type refinement target '\(target)' is not a parameter, result, or local binding.",
          span: signature.integerRefinements[target]?.span
        )
        continue
      }
      for (type, span) in matches where type != .swiftInt {
        sink.diagnostic(
          code: "semantic.type-refinement.non-int",
          message: "Type refinement target '\(target)' has Swift type \(type.displayName), not Int.",
          span: span
        )
      }
    }
  }

  private func collectLocalBindings(
    in statements: [TypedStatement],
    into bindings: inout [String: [(SemanticType, SourceSpan)]]
  ) {
    for statement in statements {
      switch statement {
      case .local(let local):
        bindings[local.name, default: []].append((local.type, local.span))
      case .ifElse(_, let thenBody, let elseBody, _):
        collectLocalBindings(in: thenBody, into: &bindings)
        collectLocalBindings(in: elseBody, into: &bindings)
      case .whileLoop(_, _, _, let body, _), .forLoop(_, _, _, _, let body, _):
        collectLocalBindings(in: body, into: &bindings)
      case .repeatLoop(let body, _, _, _, _):
        collectLocalBindings(in: body, into: &bindings)
      case .match(_, let arms, _):
        for arm in arms { collectLocalBindings(in: arm.body, into: &bindings) }
      case .assignment, .sequenceAppend, .proofStep, .throwStatement, .havoc,
        .ghostBinding, .ghostAssignment, .reveal, .lemmaCall, .return, .expression:
        continue
      }
    }
  }
}

/// One name in scope. The span is the declaration site, so a diagnostic about a later use
/// can still point at where the name came from.
struct LocalBinding: Sendable {
  let type: SemanticType
  let isMutable: Bool
  let span: SourceSpan
}

/// The lexical scope an expression is resolved in. `permitsResult` and `inContract` are what
/// separate contract-only syntax such as `\result` and `==>` from executable body syntax.
struct ExpressionContext: Sendable {
  var bindings: [String: LocalBinding]
  let returnType: SemanticType
  let permitsResult: Bool
  /// True while resolving a specification — a contract clause or a loop invariant. Quantifiers
  /// are allowed here and nowhere else.
  var inContract: Bool
  /// Declaration-wide LemmaScript-style refinements, consulted when their local binding appears.
  var integerRefinements: [String: IntegerVerificationType] = [:]
}
