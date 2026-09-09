extension ExpressionResolver {
  func resolveClusterMember(
    base: ParsedExpression, member: String, span: SourceSpan, expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TextViewCountResolution {
    guard member == "first" || member == "last" else { return .notAView }
    guard let receiver = resolveExpression(base, expected: nil, context: &context) else {
      return .resolved(nil)
    }
    guard receiver.type == .string else { return .notAView }
    guard requireSegmentation(for: ".\(member)", span: span),
      types.requireExpected(.optional(.character), expected: expected, span: span)
    else { return .resolved(nil) }
    return .resolved(
      TypedExpression(
        kind: .text(member == "first" ? .firstCluster : .lastCluster, operands: [receiver]),
        type: .optional(.character), span: span))
  }

  func resolveTextConversion(
    _ name: String, arguments: [ParsedArgument], span: SourceSpan, expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TextViewCountResolution {
    guard name == "Array" || name == "String", arguments.count == 1,
      let argument = arguments.first, argument.label == nil
    else { return .notAView }
    guard let value = resolveExpression(argument.value, expected: nil, context: &context) else {
      return .resolved(nil)
    }
    switch (name, value.type) {
    case ("Array", .string):
      guard requireSegmentation(for: "Array(String)", span: span),
        types.requireExpected(.sequence(.character), expected: expected, span: span)
      else { return .resolved(nil) }
      return .resolved(
        TypedExpression(
          kind: .text(.clusters, operands: [value]), type: .sequence(.character), span: span))
    case ("String", .character):
      guard types.requireExpected(.string, expected: expected, span: span) else {
        return .resolved(nil)
      }
      return .resolved(
        TypedExpression(kind: .text(.characterToString, operands: [value]), type: .string, span: span))
    case ("String", .string):
      guard types.requireExpected(.string, expected: expected, span: span) else {
        return .resolved(nil)
      }
      return .resolved(value)
    default:
      return .notAView
    }
  }

  func resolveClusterCall(
    receiver: TypedExpression, member: String, arguments: [ParsedArgument], span: SourceSpan,
    expected: SemanticType?, context: inout ExpressionContext
  ) -> TextViewCountResolution {
    let operations: [String: (TypedTextOperation, SemanticType, SemanticType)] = [
      "prefix": (.prefixClusters, .swiftInt, .string),
      "dropFirst": (.dropFirstClusters, .swiftInt, .string),
      "dropLast": (.dropLastClusters, .swiftInt, .string),
      "contains": (.containsCluster, .character, .boolean),
    ]
    guard receiver.type == .string, let (operation, argumentType, resultType) = operations[member]
    else { return .notAView }
    guard requireSegmentation(for: ".\(member)", span: span),
      arguments.count == 1, let argument = arguments.first, argument.label == nil,
      let operand = resolveExpression(argument.value, expected: argumentType, context: &context),
      types.requireType(operand.type, equals: argumentType, span: operand.span),
      types.requireExpected(resultType, expected: expected, span: span)
    else { return .resolved(nil) }
    return .resolved(
      TypedExpression(
        kind: .text(operation, operands: [receiver, operand]), type: resultType, span: span))
  }

  private func requireSegmentation(for operation: String, span: SourceSpan) -> Bool {
    guard textProfile.textCount != .segmentation else { return true }
    return sink.fail(
      "semantic.text.cluster-api-outside-profile",
        "'\(operation)' works on Characters, which the \(textProfile.rawValue) text profile does "
        + "not model; select the grapheme profile.",
      at: span
    )
  }
}
