// Contract-only mathematical quantifiers. Their binders are lexical values, not generic type
// variables or bounded Swift values, and are removed again after the body resolves.

extension ExpressionResolver {
  /// `forall(i, ...)` / `exists(i, ...)`. The binder ranges over the mathematical integers rather
  /// than a bounded Swift type: a quantified index is not a value the program holds, and the body
  /// is expected to bound it itself, exactly as it reads.
  func resolveQuantifier(
    _ quantifier: ParsedQuantifier,
    binder: String,
    binderType spelling: String?,
    body: ParsedExpression,
    span: SourceSpan,
    expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TypedExpression? {
    guard context.inContract else {
      sink.diagnostic(
        code: "semantic.quantifier.outside-contract",
        message: "Quantifiers may appear only in a contract.",
        span: span
      )
      return nil
    }
    guard types.requireExpected(.boolean, expected: expected, span: span) else { return nil }

    guard let binderType = IntegerVerificationType(rawValue: spelling ?? "int") else {
      sink.diagnostic(
        code: "semantic.quantifier.unsupported-binder-type",
        message: "Quantifier binder type '\(spelling ?? "")' is unsupported; use 'int' or 'nat'.",
        span: span
      )
      return nil
    }

    let shadowed = context.bindings[binder]
    context.bindings[binder] = LocalBinding(type: .swiftInt, isMutable: false, span: span)
    defer { context.bindings[binder] = shadowed }

    guard let typedBody = resolveExpression(body, expected: .boolean, context: &context) else {
      return nil
    }
    return TypedExpression(
      kind: .quantifier(
        quantifier == .forAll ? .forAll : .exists,
        binder: binder,
        binderType: binderType,
        body: typedBody
      ),
      type: .boolean,
      span: span
    )
  }
}
