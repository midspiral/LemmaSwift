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
    case .forLoop(let binder, let binderType, let head, let invariants, let body, let span):
      return lowerForLoop(
        binder: binder, binderType: binderType, head: head, invariants: invariants,
        body: body, span: span, diagnostics: &diagnostics)

    case .repeatLoop(_, _, _, _, let span),
      .throwStatement(let span), .havoc(_, _, _, _, let span),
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

    case .match(let subject, let arms, let span):
      guard let loweredSubject = lower(subject, diagnostics: &diagnostics) else { return nil }
      var loweredArms: [VerificationMatchArm] = []
      for arm in arms {
        guard let body = lowerStatements(arm.body, diagnostics: &diagnostics) else { return nil }
        loweredArms.append(
          VerificationMatchArm(
            constructorNames: arm.constructorQualifiedNames,
            binders: arm.bindings.map(\.name),
            body: body,
            span: arm.span
          )
        )
      }
      return .match(subject: loweredSubject, arms: loweredArms, span: span)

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
    case .sequenceAssignment(let name, let index, let value, let span):
      guard let loweredIndex = lower(index, diagnostics: &diagnostics),
        let loweredValue = lower(value, diagnostics: &diagnostics)
      else { return nil }
      return .sequenceAssignment(
        name: name, index: loweredIndex, value: loweredValue, span: span)
    case .sequenceAppend(let name, let value, let span):
      guard let loweredValue = lower(value, diagnostics: &diagnostics) else { return nil }
      return .sequenceAppend(name: name, value: loweredValue, span: span)
    case .setInsert(let name, let value, let span):
      guard let loweredValue = lower(value, diagnostics: &diagnostics) else { return nil }
      return .setInsert(name: name, value: loweredValue, span: span)
    case .setRemove(let name, let value, let span):
      guard let loweredValue = lower(value, diagnostics: &diagnostics) else { return nil }
      return .setRemove(name: name, value: loweredValue, span: span)
    case .dictionaryAssignment(let name, let key, let value, let span):
      guard let loweredKey = lower(key, diagnostics: &diagnostics) else { return nil }
      guard let value else {
        return .dictionaryAssignment(name: name, key: loweredKey, value: nil, span: span)
      }
      guard let loweredValue = lower(value, diagnostics: &diagnostics) else { return nil }
      return .dictionaryAssignment(name: name, key: loweredKey, value: loweredValue, span: span)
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
      integerType: local.integerType,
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


// MARK: - For loops

extension VerificationLowerer {
  /// Every `for` shape becomes one counted loop. A sequence walk gets a synthetic index and an
  /// element binding; a range walk has no element. Both carry the bounds the backend needs to
  /// state Swift's trap as an obligation.
  fileprivate func lowerForLoop(
    binder: String?,
    binderType: SemanticType,
    head: TypedLoopHead,
    invariants: [TypedExpression],
    body: [TypedStatement],
    span: SourceSpan,
    diagnostics: inout [CompilerDiagnostic]
  ) -> VerificationStatement? {
    guard let loweredInvariants = lowerExpressions(invariants, diagnostics: &diagnostics),
      let loweredBody = lowerStatements(body, diagnostics: &diagnostics)
    else { return nil }

    switch head {
    case .range(let lowerBound, let upperBound, let isClosed):
      guard let loweredLower = lower(lowerBound, diagnostics: &diagnostics),
        let loweredUpper = lower(upperBound, diagnostics: &diagnostics)
      else { return nil }
      return .countedLoop(
        index: binder ?? "lemmaIndex",
        indexType: lower(binderType),
        lower: loweredLower,
        upper: loweredUpper,
        upperIsInclusive: isClosed,
        element: nil,
        invariants: loweredInvariants,
        body: loweredBody,
        span: span
      )

    case .elements(let sequence):
      guard let loweredSequence = lower(sequence, diagnostics: &diagnostics) else { return nil }
      // The index is generated, so it cannot collide: `lemma` names are reserved.
      let index = "lemmaWalk"
      return .countedLoop(
        index: index,
        indexType: .boundedInteger(bits: 64, signed: true),
        lower: VerificationExpression(kind: .integerLiteral(0), type: .boundedInteger(bits: 64, signed: true), span: span),
        upper: VerificationExpression(kind: .sequenceCount(loweredSequence), type: .boundedInteger(bits: 64, signed: true), span: span),
        upperIsInclusive: false,
        element: binder.map {
          VerificationLoopElement(name: $0, type: lower(binderType), sequence: loweredSequence)
        },
        invariants: loweredInvariants,
        body: loweredBody,
        span: span
      )
    }
  }
}
