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
          inContract: true
        )
        let expression = ParsedExpression.fromSpecification(specification, span: annotation.span)
        guard let typed = expressions.resolveExpression(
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
          inContract: true
        )
        let expression = ParsedExpression.fromSpecification(specification, span: annotation.span)
        guard let typed = expressions.resolveExpression(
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
          message: "Contract directive '\(annotation.kind.rawValue)' is outside the verified subset.",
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

/// Re-expresses a parsed specification as body syntax. Every node inherits the annotation's
/// span, because specification offsets are relative to the annotation text and would point
/// into the wrong place if used as file spans. Malformed nodes become `.unsupported` so the
/// expression resolver reports them with its normal diagnostics rather than trapping here.
// Internal rather than private: the body parser converts a loop's  from the same
// specification grammar, and both must produce the same tree from the same text.
extension ParsedExpression {
  static func fromSpecification(_ expression: SpecificationExpression, span: SourceSpan) -> ParsedExpression {
    switch expression.kind {
    case .identifier:
      return .identifier(expression.value ?? "<missing>", span)
    case .integerLiteral:
      if let value = expression.value.flatMap(Int64.init) { return .integer(value, span) }
      return .unsupported("Invalid integer literal in specification.", span)
    case .booleanLiteral:
      return .boolean(expression.value == "true", span)
    case .undefinedLiteral:
      return .nilLiteral(span)
    case .result:
      return .result(span)
    case .unary:
      guard let operation = expression.value, let operand = expression.children.first else {
        return .unsupported("Malformed unary specification expression.", span)
      }
      return .unary(operation, fromSpecification(operand, span: span), span)
    case .binary:
      guard let operation = expression.value, expression.children.count == 2 else {
        return .unsupported("Malformed binary specification expression.", span)
      }
      return .binary(
        operation,
        fromSpecification(expression.children[0], span: span),
        fromSpecification(expression.children[1], span: span),
        span
      )
    case .memberAccess:
      guard let member = expression.value, let base = expression.children.first else {
        return .unsupported("Malformed member specification expression.", span)
      }
      return .member(fromSpecification(base, span: span), member, span)
    case .subscriptAccess:
      guard expression.children.count == 2 else {
        return .unsupported("Malformed subscript specification expression.", span)
      }
      return .subscriptAccess(
        fromSpecification(expression.children[0], span: span),
        fromSpecification(expression.children[1], span: span),
        span
      )
    case .call:
      guard let callee = expression.children.first else {
        return .unsupported("Malformed call specification expression.", span)
      }
      return .call(
        fromSpecification(callee, span: span),
        expression.children.dropFirst().map {
          // The specification grammar has no argument labels, so a contract call is positional.
          ParsedArgument(label: nil, value: fromSpecification($0, span: span))
        },
        span
      )
    case .stringLiteral:
      return .unsupported("String literals are outside the scalar/sequence subset.", span)
    case .quantifier:
      guard let quantifier = ParsedQuantifier(rawValue: expression.value ?? ""),
        let binder = expression.names.first,
        let body = expression.children.first
      else {
        return .unsupported("A quantifier needs one binder and one body.", span)
      }
      return .quantifier(
        quantifier,
        binder: binder,
        binderType: expression.binderType,
        body: fromSpecification(body, span: span),
        span: span
      )
    case .lambda:
      return .unsupported("Lambdas are outside the verified subset.", span)
    }
  }
}
