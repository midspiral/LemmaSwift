extension StatementResolver {
  func normalizeBody(
    _ body: [TypedStatement],
    returnType: SemanticType,
    declaration: RawDeclaration
  ) -> [TypedStatement] {
    if let implicitReturn = implicitReturnBody(body, returnType: returnType) {
      return implicitReturn
    }
    reportBareExpressions(in: body)
    if returnType != .void, !guaranteesReturn(body) {
      sink.diagnostic(
        code: "semantic.return.not-guaranteed",
        message: "Not every path in '\(declaration.qualifiedName)' returns a value.",
        span: declaration.span
      )
    }
    return body
  }

  private func implicitReturnBody(
    _ body: [TypedStatement],
    returnType: SemanticType
  ) -> [TypedStatement]? {
    guard returnType != .void, body.count == 1, case .expression(let expression) = body[0] else {
      return nil
    }
    guard let expression = types.coerceToExpected(expression, expected: returnType) else {
      return body
    }
    return [.return(expression, span: expression.span)]
  }

  private func reportBareExpressions(in body: [TypedStatement]) {
    for statement in body {
      guard case .expression = statement else { continue }
      sink.diagnostic(
        code: "semantic.statement.expression",
        message: "Only a single-expression function body may contain a bare expression.",
        span: statement.span
      )
    }
  }

  private func guaranteesReturn(_ body: [TypedStatement]) -> Bool {
    guard let last = body.last else { return false }
    switch last {
    case .return: return true
    case .ifElse(_, let thenBody, let elseBody, _):
      return !elseBody.isEmpty && guaranteesReturn(thenBody) && guaranteesReturn(elseBody)
    case .match(_, let arms, _):
      return !arms.isEmpty && arms.allSatisfy { guaranteesReturn($0.body) }
    default: return false
    }
  }
}
