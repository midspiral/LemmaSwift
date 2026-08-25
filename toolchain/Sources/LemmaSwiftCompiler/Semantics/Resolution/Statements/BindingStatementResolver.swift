// Resolves local bindings, assignments, and returns against the function's lexical context.

extension StatementResolver {
  /// An annotated type wins over the initializer's; without an annotation the initializer's
  /// type becomes the local's, and the equality check is then trivially satisfied.
  func resolveLocalDeclaration(
    name: String,
    isMutable: Bool,
    annotation: RawTypeReference?,
    initializer: ParsedExpression,
    span: SourceSpan,
    context: inout ExpressionContext
  ) -> TypedStatement? {
    guard context.bindings[name] == nil else {
      sink.diagnostic(
        code: "semantic.local.duplicate-name",
        message: "Local name '\(name)' is already in scope.",
        span: span
      )
      return nil
    }
    let annotatedType = annotation.flatMap {
      types.resolveType(
        $0,
        span: span,
        genericParameters: context.genericParameters,
        from: context.callableSymbolID
      )
    }
    guard
      let typedInitializer = expressions.resolveExpression(
        initializer,
        expected: annotatedType,
        context: &context
      )
    else { return nil }
    let type = annotatedType ?? typedInitializer.type
    guard types.requireType(typedInitializer.type, equals: type, span: typedInitializer.span) else {
      return nil
    }
    context.bindings[name] = LocalBinding(type: type, isMutable: isMutable, span: span)
    let local = TypedLocalDeclaration(
      name: name,
      type: type,
      integerType: context.integerRefinements[name],
      isMutable: isMutable,
      initializer: typedInitializer,
      span: span
    )
    return .local(local)
  }

  func resolveAssignment(
    name: String,
    value: ParsedExpression,
    span: SourceSpan,
    context: inout ExpressionContext
  ) -> TypedStatement? {
    guard let binding = context.bindings[name] else {
      sink.diagnostic(
        code: "semantic.assignment.unknown-name",
        message: "Cannot assign to unknown name '\(name)'.",
        span: span
      )
      return nil
    }
    guard binding.isMutable else {
      sink.diagnostic(
        code: "semantic.assignment.immutable",
        message: "Cannot assign to immutable binding '\(name)'.",
        span: span
      )
      return nil
    }
    guard
      let typedValue = expressions.resolveExpression(
        value,
        expected: binding.type,
        context: &context
      ),
      types.requireType(typedValue.type, equals: binding.type, span: typedValue.span)
    else { return nil }
    return .assignment(name: name, value: typedValue, span: span)
  }

  /// The arms are precedence-ordered: wildcard cases mean non-Void only because Void is matched
  /// first. Reordering them would silently change which diagnostic a return receives.
  func resolveReturn(
    _ expression: ParsedExpression?,
    span: SourceSpan,
    context: inout ExpressionContext
  ) -> TypedStatement? {
    switch (context.returnType, expression) {
    case (.void, nil):
      return .return(nil, span: span)
    case (.void, .some):
      sink.diagnostic(
        code: "semantic.return.unexpected-value",
        message: "A Void function cannot return a value.",
        span: span
      )
      return nil
    case (_, nil):
      sink.diagnostic(
        code: "semantic.return.missing-value",
        message: "A non-Void function must return a value.",
        span: span
      )
      return nil
    case (_, .some(let expression)):
      guard
        let typedExpression = expressions.resolveExpression(
          expression,
          expected: context.returnType,
          context: &context
        ),
        types.requireType(
          typedExpression.type,
          equals: context.returnType,
          span: typedExpression.span
        )
      else { return nil }
      return .return(typedExpression, span: span)
    }
  }
}
