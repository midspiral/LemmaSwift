struct ContractResolver {
  let sink: DiagnosticSink
  let types: SemanticTypeResolver
  let expressions: ExpressionResolver

  func resolveContract(
    _ annotations: [RawAnnotation],
    context: inout ExpressionContext
  ) -> TypedContract? {
    var requires: [TypedExpression] = []
    var ensures: [TypedExpression] = []
    var decreases: TypedExpression?
    for annotation in annotations.sorted(by: Self.annotationOrder) {
      switch annotation.kind {
      case .contract, .verify, .pure, .type:
        continue
      case .requires, .ensures:
        guard let typed = resolve(
          annotation, expected: .boolean, permitsResult: annotation.kind == .ensures,
          context: &context) else { continue }
        if annotation.kind == .requires {
          requires.append(typed)
        } else {
          ensures.append(typed)
        }
      case .decreases:
        decreases = resolve(annotation, expected: .swiftInt, permitsResult: false, context: &context)
      case .extern:
        // Not a clause. It marks the declaration as trusted, which the signature resolver has
        // already acted on, so there is nothing left to resolve here.
        continue
      case .invariant, .assert, .assume:
        sink.diagnostic(
          code: "semantic.contract.unsupported-directive",
          message:
            "Contract directive '\(annotation.kind.rawValue)' is outside the verified subset.",
          span: annotation.span
        )
      }
    }
    return TypedContract(requires: requires, ensures: ensures, decreases: decreases)
  }

  private func resolve(
    _ annotation: RawAnnotation, expected: SemanticType, permitsResult: Bool,
    context: inout ExpressionContext
  ) -> TypedExpression? {
    guard let specification = annotation.expression else {
      return sink.reject(
        "semantic.contract.missing-expression",
        "The '\(annotation.kind.rawValue)' contract has no parsed expression.", at: annotation.span)
    }
    context = ExpressionContext(
      bindings: context.bindings, returnType: context.returnType, permitsResult: permitsResult,
      inContract: true, genericParameters: context.genericParameters,
      callableSymbolID: context.callableSymbolID)
    guard let typed = expressions.resolveExpression(
      .fromSpecification(specification, span: annotation.span),
      expected: expected, context: &context),
      types.requireType(typed.type, equals: expected, span: typed.span)
    else { return nil }
    return typed
  }

  private static func annotationOrder(_ left: RawAnnotation, _ right: RawAnnotation) -> Bool {
    left.span.start.utf8Offset == right.span.start.utf8Offset
      ? left.kind.rawValue < right.kind.rawValue
      : left.span.start.utf8Offset < right.span.start.utf8Offset
  }
}
