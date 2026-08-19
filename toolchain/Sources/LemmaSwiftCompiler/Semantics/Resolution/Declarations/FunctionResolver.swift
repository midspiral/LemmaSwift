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

    guard let contract = resolveContract(of: declaration, signature: signature, parameterScope: parameterScope)
    else { return nil }
    return TypedFunction(
      symbolID: declaration.symbolID,
      qualifiedName: declaration.qualifiedName,
      parameters: signature.parameters,
      returnType: signature.returnType,
      contract: contract,
      body: typedBody,
      isTrusted: isTrusted,
      sourcePath: signature.file.sourcePath,
      sourceHash: signature.file.sourceHash,
      span: declaration.span
    )
  }

  /// A parse failure reports the parser's own code when it has one, and falls back to a
  /// generic body diagnostic pinned to the declaration otherwise.
  private func parseBody(of declaration: RawDeclaration) -> [ParsedStatement]? {
    do {
      var parser = try RawBodyParser(body: declaration.body)
      return try parser.parse()
    } catch let error as RawBodyParseError {
      sink.diagnostic(code: error.code, message: error.message, span: error.span)
      return nil
    } catch {
      sink.diagnostic(
        code: "semantic.body.invalid",
        message: "Could not parse the preserved Swift body: \(error).",
        span: declaration.span
      )
      return nil
    }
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
      inContract: false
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
}
