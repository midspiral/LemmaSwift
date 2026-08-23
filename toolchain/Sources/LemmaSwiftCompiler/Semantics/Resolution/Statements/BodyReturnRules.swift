// Decides the return shape of an already-resolved body: which single-expression body becomes
// an implicit return, which bare expressions are illegal, and whether every path returns.
// It runs after StatementResolver, and only on a body that resolved without errors, so its
// diagnostics are never speculative.

extension StatementResolver {
  /// Turns the one shape Swift allows to omit `return` into an explicit return, and rejects
  /// every other bare expression. Only ever run on a body that resolved without errors.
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

  /// Nil means the body is not the implicit-return shape at all. A body that is the right
  /// shape but the wrong type is returned unchanged, after the mismatch is reported: the
  /// original body is still the best thing to hand back.
  private func implicitReturnBody(
    _ body: [TypedStatement],
    returnType: SemanticType
  ) -> [TypedStatement]? {
    guard returnType != .void, body.count == 1, case .expression(let expression) = body[0] else {
      return nil
    }
    guard types.requireType(expression.type, equals: returnType, span: expression.span) else {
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

  /// Only the last statement can guarantee a return. An `if` needs both branches; an exhaustive
  /// enum match needs every arm. Exhaustiveness itself was established while resolving it.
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
