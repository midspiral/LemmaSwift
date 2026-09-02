// Resolves a parsed function body into typed statements, threading the lexical scope through
// so each local declaration is visible to the statements that follow it.
// The return shape of the finished body is decided separately, in BodyReturnRules.swift.

struct StatementResolver {
  let sink: DiagnosticSink
  let types: SemanticTypeResolver
  let expressions: ExpressionResolver

  /// A statement that fails to resolve is skipped rather than aborting the block, so one
  /// broken line does not hide the rest of the body's errors.
  func resolveStatements(
    _ statements: [ParsedStatement],
    context: inout ExpressionContext
  ) -> [TypedStatement] {
    var results: [TypedStatement] = []
    for statement in statements {
      guard let resolved = resolveStatement(statement, context: &context) else { continue }
      results.append(resolved)
    }
    return results
  }

  /// Returns nil for a statement that failed to resolve; the failing arm has already
  /// reported why.
  private func resolveStatement(
    _ statement: ParsedStatement,
    context: inout ExpressionContext
  ) -> TypedStatement? {
    switch statement {
    case .forLoop(let binder, let head, let invariants, let decreases, let body, let span):
      return resolveForLoop(
        binder: binder, head: head, invariants: invariants, decreases: decreases,
        body: body, span: span, context: &context)
    case .repeatLoop(_, _, _, _, let span):
      return unimplemented("A 'repeat' loop", span: span)
    case .switchStatement(let subject, let cases, let defaultBody, let defaultSpan, let span):
      return resolveSwitch(
        subject: subject,
        cases: cases,
        defaultBody: defaultBody,
        defaultSpan: defaultSpan,
        span: span,
        context: &context
      )
    case .throwStatement(let span):
      return unimplemented("A 'throw'", span: span)
    case .havoc(_, _, _, _, let span):
      return unimplemented("'//@ havoc'", span: span)
    case .ghostBinding(_, _, _, _, let span):
      return unimplemented("A ghost binding", span: span)
    case .ghostAssignment(_, _, let span):
      return unimplemented("A ghost assignment", span: span)
    case .reveal(_, let span):
      return unimplemented("'//@ reveal'", span: span)
    case .proofStep(let step, let claim, let span):
      guard let typedClaim = resolveAsSpecification(claim, context: &context) else { return nil }
      return .proofStep(step == .assert ? .assert : .assume, typedClaim, span)
    case .whileLoop(let condition, let invariants, let decreases, let body, let span):
      return resolveWhileLoop(
        condition: condition,
        invariants: invariants,
        decreases: decreases,
        body: body,
        span: span,
        context: &context
      )
    case .local(let name, _, _, _, let span) where ReservedNames.isReserved(name):
      sink.diagnostic(
        code: "semantic.name.reserved", message: ReservedNames.message(for: name), span: span)
      return nil
    case .local(let name, let isMutable, let annotation, let initializer, let span):
      return resolveLocalDeclaration(
        name: name, isMutable: isMutable, annotation: annotation,
        initializer: initializer, span: span, context: &context
      )
    case .assignment(let name, let value, let span):
      return resolveAssignment(name: name, value: value, span: span, context: &context)
    case .subscriptAssignment(let name, let index, let value, let span):
      return resolveSubscriptAssignment(
        name: name, index: index, value: value, span: span, context: &context)
    case .ifElse(let condition, let thenBody, let elseBody, let span):
      return resolveIfElse(
        condition: condition, thenBody: thenBody, elseBody: elseBody, span: span, context: &context
      )
    case .return(let expression, let span):
      return resolveReturn(expression, span: span, context: &context)
    case .expression(let expression):
      return resolveBareExpression(expression, context: &context)
    }
  }

  /// Resolves a claim in specification context, then restores the executable-body context.
  func resolveAsSpecification(
    _ expression: ParsedExpression,
    context: inout ExpressionContext
  ) -> TypedExpression? {
    let wasInContract = context.inContract
    context.inContract = true
    defer { context.inContract = wasInContract }
    return expressions.resolveExpression(expression, expected: .boolean, context: &context)
  }

  /// A form the IR can carry and this stage cannot yet resolve. Reported rather than ignored, so
  /// a feature applied halfway fails loudly instead of emitting nothing.
  private func unimplemented(_ description: String, span: SourceSpan) -> TypedStatement? {
    sink.diagnostic(
      code: "semantic.statement.unimplemented",
      message: "\(description) is not supported yet.",
      span: span
    )
    return nil
  }
}
