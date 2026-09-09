import LemmaSwiftUnicode

enum TextViewCountResolution {
  case notAView
  case resolved(TypedExpression?)
}

extension ExpressionResolver {
  func resolveTextViewCount(
    base: ParsedExpression,
    member: String,
    span: SourceSpan,
    expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TextViewCountResolution {
    guard member == "count" || member == "length",
      case .member(let inner, let view, _) = base,
      let operation = Self.textViewCount(named: view)
    else { return .notAView }
    guard let receiver = resolveExpression(inner, expected: nil, context: &context) else {
      return .resolved(nil)
    }
    guard receiver.type == .string else { return .notAView }
    guard types.requireExpected(.swiftInt, expected: expected, span: span) else {
      return .resolved(nil)
    }
    return .resolved(
      TypedExpression(kind: .text(operation, operands: [receiver]), type: .swiftInt, span: span))
  }

  private static func textViewCount(named view: String) -> TypedTextOperation? {
    switch view {
    case "utf8": .utf8Count
    case "unicodeScalars": .unicodeScalarCount
    default: nil
    }
  }

  func textOrSequenceCount(
    of base: TypedExpression, member: String, span: SourceSpan
  ) -> TypedExpression? {
    guard base.type == .string else {
      return TypedExpression(kind: .sequenceCount(base), type: .swiftInt, span: span)
    }
    switch textProfile.textCount {
    case .scalarSequence:
      return TypedExpression(kind: .sequenceCount(base), type: .swiftInt, span: span)
    case .segmentation:
      return TypedExpression(
        kind: .text(.graphemeCount, operands: [base]), type: .swiftInt, span: span)
    case .unavailable:
      return sink.reject(
        "semantic.member.text-count-outside-profile",
          "'.\(member)' on a String counts grapheme clusters, which the \(textProfile.rawValue) "
          + "text profile does not model; use '.utf8.count' or '.unicodeScalars.count'.",
        at: span
      )
    }
  }

  func requireAffixQueriesAdmitted(_ member: String, span: SourceSpan) -> Bool {
    guard textProfile.affixQueries == .unavailable else { return true }
    return sink.fail(
      "semantic.call.text-operation-outside-profile",
        "'.\(member)' is decided by canonical equivalence in Swift, which the "
        + "\(textProfile.rawValue) text profile does not model; it is refused here.",
      at: span
    )
  }
}

extension ExpressionResolver {
  func canonicalTextEquality(
    _ left: TypedExpression, _ right: TypedExpression, negated: Bool, span: SourceSpan
  ) -> TypedExpression {
    TypedExpression(
      kind: .text(negated ? .canonicalNotEqual : .canonicalEqual, operands: [left, right]),
      type: .boolean,
      span: span
    )
  }
}

extension ExpressionResolver {
  func resolveCharacterLiteral(_ value: String, span: SourceSpan) -> TypedExpression? {
    guard textProfile.admitsCharacter else {
      return sink.reject(
        "semantic.character.outside-profile",
          "'Character' is one extended grapheme cluster, which the \(textProfile.rawValue) text "
          + "profile does not model; select the grapheme profile.",
        at: span
      )
    }
    guard admitLiteral(value, span: span) else { return nil }
    let clusters = GraphemeSegmentation.stableClusters(value) ?? []
    guard clusters.count == 1 else {
      return sink.reject(
        "semantic.character.literal-not-single-cluster",
          "A Character literal must be exactly one extended grapheme cluster; this value has "
          + "\(clusters.count).",
        at: span
      )
    }
    return TypedExpression(kind: .stringLiteral(value), type: .character, span: span)
  }
}

extension ExpressionResolver {
  func admitLiteral(_ value: String, span: SourceSpan) -> Bool {
    guard let refusal = textProfile.literalRefusal(value) else { return true }
    return sink.fail(refusal.code, refusal.message, at: span)
  }
}
