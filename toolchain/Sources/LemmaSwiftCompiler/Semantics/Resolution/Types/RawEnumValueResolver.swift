// Assigns the explicit and synthesized raw values for an already-classified raw enum: integers,
// with Swift's increment for omitted literals, or String literals, with the case name for
// omitted ones — the latter checked against the module's text domain.
// Inheritance classification stays in RawEnumResolver; this collaborator owns only value rules.

extension RawEnumResolver {
  func resolveCases(
    _ cases: [RawDeclaration],
    inheritance: ResolvedRawEnumInheritance
  ) -> ResolvedRawEnum? {
    guard
      let values = RawEnumValueResolver(sink: sink, textProfile: textProfile).resolve(
        cases,
        rawType: inheritance.type
      )
    else { return nil }
    return ResolvedRawEnum(type: inheritance.type, valuesByCaseSymbolID: values)
  }
}

/// File-private so raw-value mechanics remain an implementation detail of `RawEnumResolver`.
private struct RawEnumValueResolver {
  let sink: DiagnosticSink
  let textProfile: VerificationTextProfile

  /// Duplicates are judged by scalar sequence, as Swift's compiler judges raw-value literals —
  /// never by Swift `String` equality, which would merge canonically equivalent spellings.
  private enum RawValueKey: Hashable {
    case integer(Int64)
    case text([UInt32])
  }

  func resolve(
    _ cases: [RawDeclaration],
    rawType: SemanticType?
  ) -> [String: TypedRawValue]? {
    guard let rawType else {
      guard let explicit = cases.first(where: { $0.enumRawValue != nil }) else { return [:] }
      diagnose(
        "semantic.enum.raw-value-without-type",
        "An enum case may declare a raw value only when its enum declares a raw type.",
        at: explicit.enumRawValue?.span ?? explicit.span
      )
      return nil
    }
    if let payload = cases.first(where: { !($0.callableSignature?.parameters.isEmpty ?? true) }) {
      diagnose(
        "semantic.enum.raw-associated-value",
        "A raw-value enum case cannot carry associated values.",
        at: payload.span
      )
      return nil
    }

    if rawType == .string { return resolveTextValues(cases) }
    var previous: Int64?
    var owners: [Int64: RawDeclaration] = [:]
    var values: [String: TypedRawValue] = [:]
    for enumCase in cases {
      guard let value = resolveValue(for: enumCase, after: previous) else { return nil }
      guard valueFits(value, rawType) else {
        diagnose(
          "semantic.enum.raw-value-range",
          "Raw value \(value) is outside \(rawType.displayName).",
          at: enumCase.enumRawValue?.span ?? enumCase.span
        )
        return nil
      }
      if let owner = owners[value] {
        diagnose(
          "semantic.enum.duplicate-raw-value",
          "Raw value \(value) is already used by case '\(owner.qualifiedName)'.",
          at: enumCase.enumRawValue?.span ?? enumCase.span
        )
        return nil
      }
      previous = value
      owners[value] = enumCase
      values[enumCase.symbolID] = .integer(value)
    }
    return values
  }

  /// A String enum's raw value is its literal, or its case name when none is written; each must
  /// lie in the text domain, and no two may spell the same scalar sequence.
  private func resolveTextValues(_ cases: [RawDeclaration]) -> [String: TypedRawValue]? {
    var owners: [RawValueKey: RawDeclaration] = [:]
    var values: [String: TypedRawValue] = [:]
    for enumCase in cases {
      let value: String
      switch enumCase.enumRawValue {
      case .none: value = enumCase.name
      case .string(let literal, _): value = literal
      case .some(let expression):
        diagnose(
          "semantic.enum.raw-value-expression",
          "A String enum raw value must be a string literal.",
          at: expression.span
        )
        return nil
      }
      if let refusal = textProfile.literalRefusal(value) {
        diagnose(
          refusal.code, "Raw value '\(value)': \(refusal.message)",
          at: enumCase.enumRawValue?.span ?? enumCase.span)
        return nil
      }
      let key = RawValueKey.text(value.unicodeScalars.map(\.value))
      if let owner = owners[key] {
        diagnose(
          "semantic.enum.duplicate-raw-value",
          "Raw value '\(value)' is already used by case '\(owner.qualifiedName)'.",
          at: enumCase.enumRawValue?.span ?? enumCase.span
        )
        return nil
      }
      owners[key] = enumCase
      values[enumCase.symbolID] = .text(value)
    }
    return values
  }

  private func resolveValue(
    for enumCase: RawDeclaration,
    after previous: Int64?
  ) -> Int64? {
    if let expression = enumCase.enumRawValue {
      guard let value = integerLiteral(expression) else {
        diagnose(
          "semantic.enum.raw-value-expression",
          "An Int or UInt8 enum raw value must be a decimal integer literal.",
          at: expression.span
        )
        return nil
      }
      return value
    }
    guard let previous else { return 0 }
    let incremented = previous.addingReportingOverflow(1)
    guard !incremented.overflow else {
      diagnose(
        "semantic.enum.raw-value-overflow",
        "The implicitly assigned enum raw value overflows Int.",
        at: enumCase.span
      )
      return nil
    }
    return incremented.partialValue
  }

  /// Accepts the literal forms SwiftSyntax gives decimal raw values, including a directly
  /// prefixed minus. Arithmetic expressions are deliberately not folded into constants here.
  private func integerLiteral(_ expression: ParsedExpression) -> Int64? {
    switch expression {
    case .integer(let value, _):
      value
    case .unary("-", .integer(let magnitude, _), _):
      magnitude == Int64.min ? nil : -magnitude
    default:
      nil
    }
  }

  private func valueFits(_ value: Int64, _ type: SemanticType) -> Bool {
    switch type {
    case .boundedInteger(bits: 64, signed: true): true
    case .boundedInteger(bits: 8, signed: false): value >= 0 && value <= Int64(UInt8.max)
    case .genericParameter: false
    default: false
    }
  }

  private func diagnose(_ code: String, _ message: String, at span: SourceSpan) {
    sink.diagnostic(code: code, message: message, span: span)
  }
}
