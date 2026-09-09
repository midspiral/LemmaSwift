extension ExpressionResolver {
  func applyCallable(
    _ callable: Callable, receiver: TypedExpression?, arguments: [ParsedArgument],
    calleeSpan: SourceSpan?, span: SourceSpan, expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TypedExpression? {
    let compilerSignature = calleeSpan.flatMap(bindings.expressionType).flatMap {
      types.resolveCompilerCallable($0, genericParameters: context.genericParameters)
    }
    guard callable.genericParameters.isEmpty || compilerSignature != nil else {
      return sink.reject(
        code: "semantic.generics.call-unsupported",
        message: "Generic call '\(callable.qualifiedName)' has no specialized SourceKit type fact.",
        span: span)
    }
    let declared = receiver == nil ? callable.parameters : Array(callable.parameters.dropFirst())
    let parameterTypes = compilerSignature?.parameters ?? declared.map(\.type)
    guard declared.count == arguments.count, parameterTypes.count == arguments.count else {
      return sink.reject(
        code: "semantic.call.arity",
        message: "'\(callable.qualifiedName)' takes \(declared.count) argument(s), not "
          + "\(arguments.count).", span: span)
    }
    for (parameter, argument) in zip(declared, arguments) {
      guard CallableArgumentLabels.matches(
        argument.label, expected: parameter.externalName, inContract: context.inContract)
      else {
        return sink.reject(
          code: "semantic.call.argument-label",
          message: CallableArgumentLabels.mismatch(
            expected: parameter.externalName, found: argument.label),
          span: argument.value.span)
      }
    }
    var typedArguments = receiver.map { [$0] } ?? []
    for (type, argument) in zip(parameterTypes, arguments) {
      guard let value = resolveExpression(argument.value, expected: type, context: &context) else {
        return nil
      }
      typedArguments.append(value)
    }
    let result = compilerSignature?.result ?? callable.returnType
    guard types.requireExpected(result, expected: expected, span: span) else { return nil }
    return typedCall(callable, arguments: typedArguments, returnType: result, span: span)
  }

  func typedCall(
    _ callable: Callable, arguments: [TypedExpression], returnType: SemanticType, span: SourceSpan
  ) -> TypedExpression {
    TypedExpression(
      kind: .call(
        TypedCall(
          calleeSymbolID: callable.symbolID,
          classification: callable.classification,
          arguments: arguments)),
      type: returnType, span: span)
  }
}
