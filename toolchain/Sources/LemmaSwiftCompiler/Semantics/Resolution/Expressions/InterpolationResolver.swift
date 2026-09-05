// `"\(a) items"`: Swift renders each interpolated value and concatenates the pieces. The subset
// admits the renderings it can define exactly — an integer's decimal text, a Bool's `true`/`false`,
// a String as itself, a Character as the String it is — and folds them into the same
// concatenation node `+` produces, so every profile's concatenation rule applies unchanged.

extension ExpressionResolver {
  func resolveInterpolation(
    _ segments: [ParsedInterpolationSegment],
    span: SourceSpan,
    expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TypedExpression? {
    guard types.requireExpected(.string, expected: expected, span: span) else { return nil }
    var pieces: [TypedExpression] = []
    for segment in segments {
      switch segment {
      case .text(let value):
        guard let literal = resolveStringLiteral(value, span: span, expected: .string) else {
          return nil
        }
        pieces.append(literal)
      case .expression(let expression):
        guard let piece = resolveInterpolatedValue(expression, context: &context) else {
          return nil
        }
        pieces.append(piece)
      }
    }
    guard var result = pieces.first else {
      return TypedExpression(kind: .stringLiteral(""), type: .string, span: span)
    }
    for piece in pieces.dropFirst() {
      result = TypedExpression(
        kind: .text(.concat, operands: [result, piece]), type: .string, span: span)
    }
    return result
  }

  /// The String an interpolated value renders as, or a refusal naming the type. A `String`
  /// renders as itself; anything else is a description the backend defines.
  private func resolveInterpolatedValue(
    _ expression: ParsedExpression, context: inout ExpressionContext
  ) -> TypedExpression? {
    guard let value = resolveExpression(expression, expected: nil, context: &context) else {
      return nil
    }
    let description: TypedTextOperation
    switch value.type {
    case .string: return value
    case .boundedInteger: description = .integerDescription
    case .boolean: description = .booleanDescription
    case .character: description = .characterToString
    default:
      sink.diagnostic(
        code: "semantic.interpolation.unsupported-type",
        message:
          "Only Int, UInt8, Bool, String, and Character values can be interpolated; "
          + "'\(value.type.displayName)' has no defined rendering here.",
        span: value.span
      )
      return nil
    }
    return TypedExpression(kind: .text(description, operands: [value]), type: .string, span: value.span)
  }
}
