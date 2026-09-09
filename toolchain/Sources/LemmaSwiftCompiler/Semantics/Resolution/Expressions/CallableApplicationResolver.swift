// Applies the declaration SourceKit selected, using its specialized call-site signature when
// available. Specification calls have no compiler syntax and retain the declared signature.

extension ExpressionResolver {
  /// A receiver, when present, fills the leading `self` parameter and is not a source argument, so
  /// it is excluded from arity and label checking.
  func applyCallable(
    _ callable: Callable,
    receiver: TypedExpression?,
    arguments: [ParsedArgument],
    calleeSpan: SourceSpan?,
    span: SourceSpan,
    expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TypedExpression? {
    let compilerSignature =
      calleeSpan
      .flatMap { bindings.expressionType(at: $0) }
      .flatMap {
        types.resolveCompilerCallable(
          $0, genericParameters: context.genericParameters)
      }
    guard callable.genericParameters.isEmpty || compilerSignature != nil else {
      sink.diagnostic(
        code: "semantic.generics.call-unsupported",
        message:
          "Generic call '\(callable.qualifiedName)' has no specialized SourceKit type fact.",
        span: span
      )
      return nil
    }

    let declared = receiver == nil ? callable.parameters : Array(callable.parameters.dropFirst())
    let parameterTypes = compilerSignature?.parameters ?? declared.map(\.type)
    guard declared.count == arguments.count, parameterTypes.count == arguments.count else {
      sink.diagnostic(
        code: "semantic.call.arity",
        message:
          "'\(callable.qualifiedName)' takes \(declared.count) argument(s), "
          + "not \(arguments.count).",
        span: span
      )
      return nil
    }

    for (parameter, argument) in zip(declared, arguments) {
      guard
        CallableArgumentLabels.matches(
          argument.label,
          expected: parameter.externalName,
          inContract: context.inContract
        )
      else {
        sink.diagnostic(
          code: "semantic.call.argument-label",
          message: CallableArgumentLabels.mismatch(
            expected: parameter.externalName,
            found: argument.label
          ),
          span: argument.value.span
        )
        return nil
      }
    }

    var typedArguments: [TypedExpression] = receiver.map { [$0] } ?? []
    for (parameterType, argument) in zip(parameterTypes, arguments) {
      guard
        let typed = resolveExpression(
          argument.value,
          expected: parameterType,
          context: &context
        )
      else { return nil }
      typedArguments.append(typed)
    }

    let compilerResult = bindings.expressionType(at: span).flatMap {
      types.resolveCompilerType($0, genericParameters: context.genericParameters)
    }
    let returnType = compilerResult ?? compilerSignature?.result ?? callable.returnType
    guard types.requireExpected(returnType, expected: expected, span: span) else {
      return nil
    }
    return typedCall(
      callable,
      arguments: typedArguments,
      returnType: returnType,
      span: span
    )
  }

  func typedCall(
    _ callable: Callable,
    arguments: [TypedExpression],
    returnType: SemanticType,
    span: SourceSpan
  ) -> TypedExpression {
    TypedExpression(
      kind: .call(
        TypedCall(
          calleeSymbolID: callable.symbolID,
          classification: callable.classification,
          arguments: arguments
        )
      ),
      type: returnType,
      span: span
    )
  }
}
