// The statement half of the lower stage: a function body, in source order, one typed
// statement at a time. A nil result means some nested step refused; it is propagated, never
// swallowed, so a body is never lowered to a shorter body than the source declared.
// The expressions inside these statements are lowered by VerificationLowerer+Expressions.swift.

extension VerificationLowerer {
  /// Refuses the whole body as soon as one statement refuses, so no half-lowered body reaches
  /// a backend.
  func lowerStatements(
    _ statements: [TypedStatement],
    diagnostics: inout [CompilerDiagnostic]
  ) -> [VerificationStatement]? {
    var results: [VerificationStatement] = []
    for statement in statements {
      guard let lowered = lower(statement, diagnostics: &diagnostics) else { return nil }
      results.append(lowered)
    }
    return results
  }

  // One exhaustive dispatch over the closed set of statement shapes. Every arm yields exactly
  // one verification statement; the two shapes with real work of their own are the methods
  // below. There is no `default`, so a new statement shape fails the build.
  private func lower(
    _ statement: TypedStatement,
    diagnostics: inout [CompilerDiagnostic]
  ) -> VerificationStatement? {
    switch statement {
    case .local(let local):
      return lowerLocal(local, diagnostics: &diagnostics)
    case .forLoop(_, _, _, _, _, let span), .repeatLoop(_, _, _, _, let span),
      .match(_, _, let span), .throwStatement(let span), .havoc(_, _, _, _, let span),
      .ghostBinding(_, _, _, _, let span), .ghostAssignment(_, _, let span),
      .reveal(_, let span), .lemmaCall(_, let span):
      // Unreachable until the matching resolver arm lands. Reported so a half-applied feature
      // fails loudly rather than silently dropping a statement from the proof.
      diagnostics.append(
        CompilerDiagnostic(
          severity: .error,
          code: "lowering.statement.unimplemented",
          message: "This statement form has no lowering yet.",
          span: span
        )
      )
      return nil

    case .proofStep(let step, let claim, let span):
      guard let loweredClaim = lower(claim, diagnostics: &diagnostics) else { return nil }
      return .proofStep(step == .assert ? .assert : .assume, loweredClaim, span)

    case .whileLoop(let condition, let invariants, let decreases, let body, let span):
      guard let loweredCondition = lower(condition, diagnostics: &diagnostics),
        let loweredInvariants = lowerExpressions(invariants, diagnostics: &diagnostics),
        let loweredBody = lowerStatements(body, diagnostics: &diagnostics)
      else { return nil }
      var loweredDecreases: VerificationExpression?
      if let decreases {
        guard let measure = lower(decreases, diagnostics: &diagnostics) else { return nil }
        loweredDecreases = measure
      }
      return .whileLoop(
        condition: loweredCondition,
        invariants: loweredInvariants,
        decreases: loweredDecreases,
        body: loweredBody,
        span: span
      )
    case .assignment(let name, let value, let span):
      guard let loweredValue = lower(value, diagnostics: &diagnostics) else { return nil }
      return .assignment(name: name, value: loweredValue, span: span)
    case .ifElse(let condition, let thenBody, let elseBody, let span):
      return lowerIfElse(
        condition: condition,
        thenBody: thenBody,
        elseBody: elseBody,
        span: span,
        diagnostics: &diagnostics
      )
    case .return(let expression, let span):
      guard let expression else { return .return(nil, span: span) }
      guard let loweredExpression = lower(expression, diagnostics: &diagnostics) else { return nil }
      return .return(loweredExpression, span: span)
    case .expression(let expression):
      guard let loweredExpression = lower(expression, diagnostics: &diagnostics) else { return nil }
      return .expression(loweredExpression)
    }
  }

  /// Mutability and the declared type are carried across because the prover needs both: one to
  /// allow a later assignment, the other to size the arithmetic obligations on this variable.
  private func lowerLocal(
    _ local: TypedLocalDeclaration,
    diagnostics: inout [CompilerDiagnostic]
  ) -> VerificationStatement? {
    guard let initializer = lower(local.initializer, diagnostics: &diagnostics) else { return nil }
    return .local(
      name: local.name,
      type: lower(local.type),
      isMutable: local.isMutable,
      initializer: initializer,
      span: local.span
    )
  }

  /// Condition, then-branch and else-branch are lowered in that order and the first refusal
  /// stops the rest: a branch after a refused one is never visited.
  private func lowerIfElse(
    condition: TypedExpression,
    thenBody: [TypedStatement],
    elseBody: [TypedStatement],
    span: SourceSpan,
    diagnostics: inout [CompilerDiagnostic]
  ) -> VerificationStatement? {
    guard let loweredCondition = lower(condition, diagnostics: &diagnostics),
      let loweredThen = lowerStatements(thenBody, diagnostics: &diagnostics),
      let loweredElse = lowerStatements(elseBody, diagnostics: &diagnostics)
    else { return nil }
    return .ifElse(
      condition: loweredCondition,
      thenBody: loweredThen,
      elseBody: loweredElse,
      span: span
    )
  }
}
