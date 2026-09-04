// The text-profile decisions that sit inside the general expression rules: whether `.count`
// and the affix queries keep their Swift meaning under the module's profile, and the two view
// counts — `s.utf8.count` and `s.unicodeScalars.count` — that every profile answers exactly.
// They live apart from the sequence and call resolvers so those files carry the shape of an
// access and this one carries what the profile permits.

import LemmaSwiftUnicode

/// Whether a member access was a text view count. `notAView` lets the general member walk
/// continue; `resolved` is the answer, nil when the view count was recognised but ill-typed.
enum TextViewCountResolution {
  case notAView
  case resolved(TypedExpression?)
}

extension ExpressionResolver {
  /// `s.utf8.count` and `s.unicodeScalars.count` on a String receiver. A struct may declare a
  /// field named `utf8`, so the inner base is resolved first and only a String selects the view.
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

  /// `.count` on a String counts grapheme clusters: `|s|` where every scalar is its own
  /// cluster, the segmentation summary's `GraphemeCount` where the profile models clusters, and
  /// a refusal naming the view counts elsewhere. Any other countable base is a sequence count.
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
      sink.diagnostic(
        code: "semantic.member.text-count-outside-profile",
        message:
          "'.\(member)' on a String counts grapheme clusters, which the \(textProfile.rawValue) "
          + "text profile does not model; use '.utf8.count' or '.unicodeScalars.count'.",
        span: span
      )
      return nil
    }
  }

  /// `hasPrefix`/`hasSuffix` are decided Character by Character in Swift, so a profile that
  /// models neither equality nor segmentation cannot model them.
  func requireAffixQueriesAdmitted(_ member: String, span: SourceSpan) -> Bool {
    guard textProfile.affixQueries == .unavailable else { return true }
    sink.diagnostic(
      code: "semantic.call.text-operation-outside-profile",
      message:
        "'.\(member)' is decided by canonical equivalence in Swift, which the "
        + "\(textProfile.rawValue) text profile does not model; it is refused here.",
      span: span
    )
    return false
  }
}

extension ExpressionResolver {
  /// `a == b` on strings where the profile decides equality by normal form. A distinct node
  /// rather than a `.binary(.equal)`: the backend spells it through `NFC`, and nothing
  /// downstream may mistake it for the sequence comparison it is not.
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
  /// A string literal in `Character` position: one extended grapheme cluster, which only a
  /// segmenting profile can check, and which the same segmentation summary later spells.
  func resolveCharacterLiteral(_ value: String, span: SourceSpan) -> TypedExpression? {
    guard textProfile.admitsCharacter else {
      sink.diagnostic(
        code: "semantic.character.outside-profile",
        message:
          "'Character' is one extended grapheme cluster, which the \(textProfile.rawValue) text "
          + "profile does not model; select the grapheme profile.",
        span: span
      )
      return nil
    }
    guard admitLiteral(value, span: span) else { return nil }
    let clusters = GraphemeSegmentation.stableClusters(value) ?? []
    guard clusters.count == 1 else {
      sink.diagnostic(
        code: "semantic.character.literal-not-single-cluster",
        message:
          "A Character literal must be exactly one extended grapheme cluster; this value has "
          + "\(clusters.count).",
        span: span
      )
      return nil
    }
    return TypedExpression(kind: .stringLiteral(value), type: .character, span: span)
  }
}

extension ExpressionResolver {
  /// Reports the profile's refusal of a literal, if any; true when the literal is admitted.
  func admitLiteral(_ value: String, span: SourceSpan) -> Bool {
    guard let refusal = textProfile.literalRefusal(value) else { return true }
    sink.diagnostic(code: refusal.code, message: refusal.message, span: span)
    return false
  }
}
