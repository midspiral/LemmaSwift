// Applies a selected callable after lookup has settled its identity. Generic source calls stop at
// the declaration-identity boundary; monomorphic calls continue through labels and argument types.

extension ExpressionResolver {
  /// A receiver, when present, fills the leading `self` parameter and is not a source argument, so
  /// it is excluded from arity and label checking.
  func applyCallable(
    _ callable: Callable,
    receiver: TypedExpression?,
    arguments: [ParsedArgument],
    span: SourceSpan,
    expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TypedExpression? {
    guard callable.genericParameters.isEmpty else {
      sink.diagnostic(
        code: "semantic.generics.call-unsupported",
        message:
          "Calls to generic verified function '\(callable.qualifiedName)' are unsupported until "
          + "LemmaSwift can confirm Swift's resolved declaration. Verify the generic helper as "
          + "a standalone declaration.",
        span: span
      )
      return nil
    }

    let declared = receiver == nil ? callable.parameters : Array(callable.parameters.dropFirst())
    guard declared.count == arguments.count else {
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
    for (parameter, argument) in zip(declared, arguments) {
      guard
        let typed = resolveExpression(
          argument.value,
          expected: parameter.type,
          context: &context
        )
      else { return nil }
      typedArguments.append(typed)
    }

    guard types.requireExpected(callable.returnType, expected: expected, span: span) else {
      return nil
    }
    return typedCall(
      callable,
      arguments: typedArguments,
      returnType: callable.returnType,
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
