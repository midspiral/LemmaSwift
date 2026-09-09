struct ResolvedFunctionSignature: Sendable {
  let file: RawSourceFile
  let declaration: RawDeclaration
  let genericParameters: [String]
  let parameters: [TypedParameter]
  let returnType: SemanticType
  let returnIntegerType: IntegerVerificationType?
  let integerRefinements: [String: RawTypeRefinement]
}

struct FunctionResolver {
  let sink: DiagnosticSink
  let statements: StatementResolver
  let contracts: ContractResolver

  func resolve(_ signature: ResolvedFunctionSignature) -> TypedFunction? {
    let declaration = signature.declaration
    let trusted = declaration.selection == .external
    let parameters = parameterBindings(for: signature)
    var body: [TypedStatement] = []
    if !trusted {
      guard let parsed = parseBody(of: declaration) else { return nil }
      body = resolveBody(parsed, signature: signature, parameters: parameters)
    }
    validateIntegerRefinements(signature, body: body)
    guard let contract = resolveContract(
      declaration, signature: signature, parameters: parameters) else { return nil }
    return TypedFunction(
      symbolID: declaration.symbolID,
      qualifiedName: declaration.qualifiedName,
      genericParameters: signature.genericParameters,
      parameters: signature.parameters,
      returnType: signature.returnType,
      returnIntegerType: signature.returnIntegerType,
      contract: contract,
      body: body,
      forcePure: declaration.annotations.contains { $0.kind == .pure },
      isTrusted: trusted,
      sourcePath: signature.file.sourcePath,
      sourceHash: signature.file.sourceHash,
      span: declaration.span)
  }

  private func parseBody(of declaration: RawDeclaration) -> [ParsedStatement]? {
    if let body = declaration.body.statements { return body }
    if let failure = declaration.body.loweringFailure {
      return sink.reject(code: failure.code, message: failure.message, span: failure.span)
    }
    return sink.reject(
      code: "semantic.body.missing-syntax",
      message: "The selected declaration has no preserved body syntax.", span: declaration.span)
  }

  private func parameterBindings(
    for signature: ResolvedFunctionSignature
  ) -> [String: LocalBinding] {
    signature.parameters.reduce(into: [:]) {
      $0[$1.localName] = LocalBinding(type: $1.type, isMutable: false, span: $1.span)
    }
  }

  private func context(
    _ signature: ResolvedFunctionSignature, parameters: [String: LocalBinding],
    inContract: Bool
  ) -> ExpressionContext {
    ExpressionContext(
      bindings: parameters, returnType: signature.returnType, permitsResult: false,
      inContract: inContract,
      integerRefinements: inContract ? [:] : signature.integerRefinements.mapValues(\.type),
      genericParameters: Set(signature.genericParameters),
      callableSymbolID: signature.declaration.symbolID)
  }

  private func resolveBody(
    _ body: [ParsedStatement], signature: ResolvedFunctionSignature,
    parameters: [String: LocalBinding]
  ) -> [TypedStatement] {
    var context = context(signature, parameters: parameters, inContract: false)
    let diagnosticCount = sink.count
    let resolved = statements.resolveStatements(body, context: &context)
    guard sink.count == diagnosticCount else { return resolved }
    return statements.normalizeBody(
      resolved, returnType: signature.returnType, declaration: signature.declaration)
  }

  private func resolveContract(
    _ declaration: RawDeclaration, signature: ResolvedFunctionSignature,
    parameters: [String: LocalBinding]
  ) -> TypedContract? {
    var context = context(signature, parameters: parameters, inContract: true)
    return contracts.resolveContract(declaration.annotations, context: &context)
  }

  private func validateIntegerRefinements(
    _ signature: ResolvedFunctionSignature, body: [TypedStatement]
  ) {
    var bindings: [String: [(SemanticType, SourceSpan)]] = [:]
    for parameter in signature.parameters {
      bindings[parameter.localName, default: []].append((parameter.type, parameter.span))
    }
    bindings["\\result", default: []].append((signature.returnType, signature.declaration.span))
    collectLocalBindings(body, into: &bindings)
    for target in signature.integerRefinements.keys.sorted() {
      guard let matches = bindings[target], !matches.isEmpty else {
        sink.diagnostic(
          code: "semantic.type-refinement.unknown-target",
          message: "Type refinement target '\(target)' is not a parameter, result, or local binding.",
          span: signature.integerRefinements[target]?.span)
        continue
      }
      for (type, span) in matches where type != .swiftInt {
        sink.diagnostic(
          code: "semantic.type-refinement.non-int",
          message: "Type refinement target '\(target)' has Swift type \(type.displayName), not Int.",
          span: span)
      }
    }
  }

  private func collectLocalBindings(
    _ statements: [TypedStatement], into bindings: inout [String: [(SemanticType, SourceSpan)]]
  ) {
    for statement in statements {
      switch statement {
      case .local(let local):
        bindings[local.name, default: []].append((local.type, local.span))
      case .ifElse(_, let a, let b, _): collectLocalBindings(a + b, into: &bindings)
      case .whileLoop(_, _, _, let body, _), .forLoop(_, _, _, _, let body, _),
        .repeatLoop(let body, _, _, _, _): collectLocalBindings(body, into: &bindings)
      case .match(_, let arms, _): collectLocalBindings(arms.flatMap(\.body), into: &bindings)
      default: break
      }
    }
  }
}
