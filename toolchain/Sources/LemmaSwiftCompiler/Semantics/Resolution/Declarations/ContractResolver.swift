// Resolves a declaration's annotations into the typed contract that lowering will emit as
// Dafny requires/ensures clauses. Annotations are re-expressed as body syntax first, so one
// expression resolver covers both contracts and executable bodies; that bridge is at the
// bottom of this file and exists for no other caller.

struct ContractResolver {
  let sink: DiagnosticSink
  let types: SemanticTypeResolver
  let expressions: ExpressionResolver

  /// Returns an optional even though it never fails outright: the caller's `guard let` is
  /// the seam where a future contract-level failure would abort the whole function.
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
        guard let specification = annotation.expression else {
          sink.diagnostic(
            code: "semantic.contract.missing-expression",
            message: "The '\(annotation.kind.rawValue)' contract has no parsed expression.",
            span: annotation.span
          )
          continue
        }
        context = ExpressionContext(
          bindings: context.bindings,
          returnType: context.returnType,
          permitsResult: annotation.kind == .ensures,
          inContract: true,
          genericParameters: context.genericParameters,
          callableSymbolID: context.callableSymbolID
        )
        let expression = ParsedExpression.fromSpecification(specification, span: annotation.span)
        guard
          let typed = expressions.resolveExpression(
            expression,
            expected: .boolean,
            context: &context
          ), types.requireType(typed.type, equals: .boolean, span: typed.span)
        else { continue }
        if annotation.kind == .requires {
          requires.append(typed)
        } else {
          ensures.append(typed)
        }
      case .decreases:
        guard let specification = annotation.expression else {
          sink.diagnostic(
            code: "semantic.contract.missing-expression",
            message: "The 'decreases' contract has no parsed expression.",
            span: annotation.span
          )
          continue
        }
        context = ExpressionContext(
          bindings: context.bindings,
          returnType: context.returnType,
          permitsResult: false,
          inContract: true,
          genericParameters: context.genericParameters,
          callableSymbolID: context.callableSymbolID
        )
        let expression = ParsedExpression.fromSpecification(specification, span: annotation.span)
        guard
          let typed = expressions.resolveExpression(
            expression,
            expected: .swiftInt,
            context: &context
          ), types.requireType(typed.type, equals: .swiftInt, span: typed.span)
        else { continue }
        decreases = typed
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

  /// Source position first, then kind, so two annotations on the same line still resolve in
  /// a fixed order and the emitted clause order is reproducible.
  private static func annotationOrder(_ left: RawAnnotation, _ right: RawAnnotation) -> Bool {
    left.span.start.utf8Offset == right.span.start.utf8Offset
      ? left.kind.rawValue < right.kind.rawValue
      : left.span.start.utf8Offset < right.span.start.utf8Offset
  }
}
