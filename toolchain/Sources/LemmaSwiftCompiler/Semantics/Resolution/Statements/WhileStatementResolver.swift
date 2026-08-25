// Resolves while-loop conditions, proof annotations, and isolated body scope.

extension StatementResolver {
  /// Invariants resolve in specification context and the decreases measure as an integer. The body
  /// may mutate its own scope, but bindings it introduces do not escape the loop.
  func resolveWhileLoop(
    condition: ParsedExpression,
    invariants: [ParsedExpression],
    decreases: ParsedExpression?,
    body: [ParsedStatement],
    span: SourceSpan,
    context: inout ExpressionContext
  ) -> TypedStatement? {
    guard
      let typedCondition = expressions.resolveExpression(
        condition,
        expected: .boolean,
        context: &context
      )
    else { return nil }

    var typedInvariants: [TypedExpression] = []
    for invariant in invariants {
      guard let typed = resolveAsSpecification(invariant, context: &context) else { return nil }
      typedInvariants.append(typed)
    }

    var typedDecreases: TypedExpression?
    if let decreases {
      guard
        let measure = expressions.resolveExpression(
          decreases,
          expected: .swiftInt,
          context: &context
        )
      else { return nil }
      typedDecreases = measure
    }

    var bodyContext = context
    let typedBody = resolveStatements(body, context: &bodyContext)
    return .whileLoop(
      condition: typedCondition,
      invariants: typedInvariants,
      decreases: typedDecreases,
      body: typedBody,
      span: span
    )
  }
}
