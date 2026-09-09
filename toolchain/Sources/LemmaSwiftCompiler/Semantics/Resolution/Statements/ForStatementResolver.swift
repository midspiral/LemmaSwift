// Resolves range and sequence for-loops, including binder scope and invariants.

extension StatementResolver {
  /// The range is the measure, so an explicit `//@ decreases` is refused rather than ignored.
  func resolveForLoop(
    binder: String?,
    head: ParsedLoopHead,
    invariants: [ParsedExpression],
    decreases: ParsedExpression?,
    body: [ParsedStatement],
    span: SourceSpan,
    context: inout ExpressionContext
  ) -> TypedStatement? {
    if let decreases {
      return sink.reject(
        "semantic.loop.for-with-decreases",
        "A 'for' loop terminates by its range, so it takes no '//@ decreases'.", at: decreases.span
      )
    }
    if let binder, ReservedNames.isReserved(binder) {
      return sink.reject("semantic.name.reserved", ReservedNames.message(for: binder), at: span)
    }

    guard let resolved = resolveLoopHead(head, span: span, context: &context) else { return nil }

    // The binder is visible only inside the loop and its invariants.
    var loopContext = context
    if let binder {
      loopContext.bindings[binder] = LocalBinding(
        type: resolved.binderType,
        isMutable: false,
        span: span
      )
    }

    var typedInvariants: [TypedExpression] = []
    for invariant in invariants {
      guard let typed = resolveAsSpecification(invariant, context: &loopContext) else { return nil }
      typedInvariants.append(typed)
    }

    var bodyContext = loopContext
    let typedBody = resolveStatements(body, context: &bodyContext)
    return .forLoop(
      binder: binder,
      binderType: resolved.binderType,
      head: resolved.head,
      invariants: typedInvariants,
      body: typedBody,
      span: span
    )
  }

  /// A range binds an Int; a sequence binds its element type.
  private func resolveLoopHead(
    _ head: ParsedLoopHead,
    span: SourceSpan,
    context: inout ExpressionContext
  ) -> (head: TypedLoopHead, binderType: SemanticType)? {
    switch head {
    case .range(let lower, let upper, let isClosed):
      guard
        let typedLower = expressions.resolveExpression(
          lower,
          expected: .swiftInt,
          context: &context
        ),
        let typedUpper = expressions.resolveExpression(
          upper,
          expected: .swiftInt,
          context: &context
        )
      else { return nil }
      return (.range(lower: typedLower, upper: typedUpper, isClosed: isClosed), .swiftInt)
    case .elements(let sequence):
      guard
        let typedSequence = expressions.resolveExpression(
          sequence,
          expected: nil,
          context: &context
        )
      else { return nil }
      // A String walks its Characters — under a profile that models them, as the sequence of
      // clusters the segmentation summary defines.
      if typedSequence.type == .string, expressions.textProfile.textCount == .segmentation {
        let clusters = TypedExpression(
          kind: .text(.clusters, operands: [typedSequence]), type: .sequence(.character),
          span: typedSequence.span)
        return (.elements(clusters), .character)
      }
      guard case .sequence(let element) = typedSequence.type else {
        return sink.reject(
          "semantic.loop.not-a-sequence",
          "A 'for' loop walks a range or a sequence, and this is neither.", at: sequence.span
        )
      }
      return (.elements(typedSequence), element)
    }
  }
}
