extension StatementResolver {
  func resolveLocalDeclaration(
    name: String, isMutable: Bool, annotation _: RawTypeReference?,
    initializer: ParsedExpression, span: SourceSpan, context: inout ExpressionContext
  ) -> TypedStatement? {
    guard context.bindings[name] == nil else {
      return sink.reject(
        code: "semantic.local.duplicate-name",
        message: "Local name '\(name)' is already in scope.", span: span)
    }
    guard let compilerType = expressions.bindings.variableType(in: span) else {
      return sink.reject(
        code: "semantic.compiler-binding.missing-variable-type",
        message: "SourceKit did not provide the inferred type of local '\(name)'.", span: span)
    }
    guard let type = types.resolveCompilerType(
      compilerType, genericParameters: context.genericParameters)
    else {
      return sink.reject(
        code: "semantic.type.unsupported",
        message: "Type '\(compilerType.spelling)' is outside the verification subset.", span: span)
    }
    guard let initializer = expressions.resolveExpression(
      initializer, expected: type, context: &context),
      types.requireType(initializer.type, equals: type, span: initializer.span)
    else { return nil }
    context.bindings[name] = LocalBinding(type: type, isMutable: isMutable, span: span)
    return .local(
      TypedLocalDeclaration(
        name: name, type: type, integerType: context.integerRefinements[name],
        isMutable: isMutable, initializer: initializer, span: span))
  }

  func resolveAssignment(
    name: String, value: ParsedExpression, span: SourceSpan,
    context: inout ExpressionContext
  ) -> TypedStatement? {
    guard let binding = context.bindings[name] else {
      return sink.reject(
        code: "semantic.assignment.unknown-name",
        message: "Cannot assign to unknown name '\(name)'.", span: span)
    }
    guard binding.isMutable else {
      return sink.reject(
        code: "semantic.assignment.immutable",
        message: "Cannot assign to immutable binding '\(name)'.", span: span)
    }
    guard let value = expressions.resolveExpression(value, expected: binding.type, context: &context),
      types.requireType(value.type, equals: binding.type, span: value.span)
    else { return nil }
    return .assignment(name: name, value: value, span: span)
  }

  func resolveReturn(
    _ expression: ParsedExpression?, span: SourceSpan, context: inout ExpressionContext
  ) -> TypedStatement? {
    switch (context.returnType, expression) {
    case (.void, nil): return .return(nil, span: span)
    case (.void, .some):
      return sink.reject(
        code: "semantic.return.unexpected-value",
        message: "A Void function cannot return a value.", span: span)
    case (_, nil):
      return sink.reject(
        code: "semantic.return.missing-value",
        message: "A non-Void function must return a value.", span: span)
    case (_, .some(let expression)):
      guard let value = expressions.resolveExpression(
        expression, expected: context.returnType, context: &context),
        types.requireType(value.type, equals: context.returnType, span: value.span)
      else { return nil }
      return .return(value, span: span)
    }
  }
}
