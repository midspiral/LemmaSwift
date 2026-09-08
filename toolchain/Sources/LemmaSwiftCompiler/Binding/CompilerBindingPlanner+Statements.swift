extension CompilerBindingPlanBuilder {
  mutating func recordStatement(
    _ statement: ParsedStatement,
    context: CompilerBindingContext
  ) {
    switch statement {
    case .local(_, _, let annotation, let initializer, let span):
      if let annotation {
        recordTypeReference(annotation, span: span, context: context)
      }
      recordExpression(initializer, context: context, resultReason: .localBindingType)

    case .assignment(let name, let value, let span):
      recordQuery(
        kind: .references,
        reason: .assignmentTarget,
        span: span,
        writtenName: name,
        context: context
      )
      recordExpression(value, context: context, resultReason: .expressionResultType)

    case .subscriptAssignment(let name, let index, let value, let span):
      recordQuery(
        kind: .references,
        reason: .subscriptMutationTarget,
        span: span,
        writtenName: name,
        context: context
      )
      recordExpression(index, context: context, resultReason: .expressionResultType)
      recordExpression(value, context: context, resultReason: .expressionResultType)

    case .proofStep(_, let expression, _):
      recordExpression(expression, context: context, resultReason: .expressionResultType)

    case .whileLoop(let condition, let invariants, let decreases, let body, _):
      recordExpression(condition, context: context, resultReason: .expressionResultType)
      invariants.forEach {
        recordExpression($0, context: context, resultReason: .expressionResultType)
      }
      if let decreases {
        recordExpression(decreases, context: context, resultReason: .expressionResultType)
      }
      body.forEach { recordStatement($0, context: context) }

    case .forLoop(_, let head, let invariants, let decreases, let body, _):
      recordLoopHead(head, context: context)
      invariants.forEach {
        recordExpression($0, context: context, resultReason: .expressionResultType)
      }
      if let decreases {
        recordExpression(decreases, context: context, resultReason: .expressionResultType)
      }
      body.forEach { recordStatement($0, context: context) }

    case .repeatLoop(let body, let condition, let invariants, let decreases, _):
      body.forEach { recordStatement($0, context: context) }
      recordExpression(condition, context: context, resultReason: .expressionResultType)
      invariants.forEach {
        recordExpression($0, context: context, resultReason: .expressionResultType)
      }
      if let decreases {
        recordExpression(decreases, context: context, resultReason: .expressionResultType)
      }

    case .switchStatement(let subject, let cases, let defaultBody, _, _):
      recordExpression(subject, context: context, resultReason: .switchSubjectType)
      for switchCase in cases {
        switchCase.patterns.forEach { recordPattern($0, context: context) }
        switchCase.body.forEach { recordStatement($0, context: context) }
      }
      defaultBody?.forEach { recordStatement($0, context: context) }

    case .throwStatement:
      return

    case .havoc(let name, let annotation, _, _, let span):
      recordQuery(
        kind: .references,
        reason: .assignmentTarget,
        span: span,
        writtenName: name,
        context: context
      )
      if let annotation {
        recordTypeReference(annotation, span: span, context: context)
      }

    case .ghostBinding(_, _, let annotation, let value, let span):
      recordTypeReference(annotation, span: span, context: context)
      recordExpression(value, context: context, resultReason: .localBindingType)

    case .ghostAssignment(let name, let value, let span):
      recordQuery(
        kind: .references,
        reason: .assignmentTarget,
        span: span,
        writtenName: name,
        context: context
      )
      recordExpression(value, context: context, resultReason: .expressionResultType)

    case .reveal(let name, let span):
      recordQuery(
        kind: .references,
        reason: .revealTarget,
        span: span,
        writtenName: name,
        context: context
      )

    case .ifElse(let condition, let thenBody, let elseBody, _):
      recordExpression(condition, context: context, resultReason: .expressionResultType)
      thenBody.forEach { recordStatement($0, context: context) }
      elseBody.forEach { recordStatement($0, context: context) }

    case .return(let value, _):
      if let value {
        recordExpression(value, context: context, resultReason: .expressionResultType)
      }

    case .expression(let expression):
      recordExpression(expression, context: context, resultReason: .expressionResultType)
    }
  }

  private mutating func recordLoopHead(
    _ head: ParsedLoopHead,
    context: CompilerBindingContext
  ) {
    switch head {
    case .range(let lower, let upper, _):
      recordExpression(lower, context: context, resultReason: .expressionResultType)
      recordExpression(upper, context: context, resultReason: .expressionResultType)
    case .elements(let elements):
      recordExpression(elements, context: context, resultReason: .expressionResultType)
    }
  }

  private mutating func recordPattern(
    _ pattern: ParsedCasePattern,
    context: CompilerBindingContext
  ) {
    recordQuery(
      kind: .cursorInfo,
      reason: .switchCaseConstructor,
      span: pattern.span,
      writtenName: [pattern.typeName, pattern.caseName].compactMap { $0 }.joined(separator: "."),
      context: context
    )
  }
}
