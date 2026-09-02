// The text-profile decisions that sit inside the general expression rules: whether `.count`
// and the affix queries keep their Swift meaning under the module's profile, and the two view
// counts — `s.utf8.count` and `s.unicodeScalars.count` — that every profile answers exactly.
// They live apart from the sequence and call resolvers so those files carry the shape of an
// access and this one carries what the profile permits.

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

  /// `.count` on a String counts grapheme clusters, which only a profile whose every scalar is
  /// its own cluster can spell as `|s|`; elsewhere it is refused, naming the view counts instead.
  func requireGraphemeCountAdmitted(
    of base: TypedExpression, member: String, span: SourceSpan
  ) -> Bool {
    guard base.type == .string, !textProfile.admitsGraphemeCount else { return true }
    sink.diagnostic(
      code: "semantic.member.text-count-outside-profile",
      message:
        "'.\(member)' on a String counts grapheme clusters, which the \(textProfile.rawValue) "
        + "text profile does not model; use '.utf8.count' or '.unicodeScalars.count'.",
      span: span
    )
    return false
  }

  /// `hasPrefix`/`hasSuffix` are decided by canonical equivalence in Swift, so a profile that
  /// cannot model equality cannot model them either.
  func requireAffixQueriesAdmitted(_ member: String, span: SourceSpan) -> Bool {
    guard !textProfile.admitsAffixQueries else { return true }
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
