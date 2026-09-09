// Admits only a compiler-selected declaration that was predeclared as verified or trusted.

extension ExpressionResolver {
  func resolveCompilerSelectedCall(
    named name: String,
    target: RawDeclaration?,
    arguments: [ParsedArgument],
    calleeSpan: SourceSpan,
    span: SourceSpan,
    expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TypedExpression? {
    guard let target else {
      sink.diagnostic(
        code: "semantic.call.unknown",
        message: "'\(name)' is not a verified function in this compilation.", span: span)
      return nil
    }
    let callable: Callable
    switch callables.lookup(target.symbolID) {
    case .found(let match): callable = match
    case .unavailable:
      sink.diagnostic(
        code: "semantic.call.unverified-lexical-target",
        message:
          "'\(name)' resolves to '\(target.qualifiedName)', which is not an admitted verified "
          + "or trusted callable.",
        span: span)
      return nil
    }
    return applyCallable(
      callable, receiver: nil, arguments: arguments,
      calleeSpan: calleeSpan,
      span: span, expected: expected, context: &context)
  }
}
