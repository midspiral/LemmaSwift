extension RawEnumResolver {
  func resolveCases(
    _ cases: [RawDeclaration], inheritance: ResolvedRawEnumInheritance
  ) -> ResolvedRawEnum? {
    RawEnumValueResolver(sink: sink, textProfile: textProfile)
      .resolve(cases, rawType: inheritance.type)
      .map { ResolvedRawEnum(type: inheritance.type, valuesByCaseSymbolID: $0) }
  }
}

private struct RawEnumValueResolver {
  let sink: DiagnosticSink
  let textProfile: VerificationTextProfile

  func resolve(
    _ cases: [RawDeclaration], rawType: SemanticType?
  ) -> [String: TypedRawValue]? {
    guard let rawType else {
      guard let explicit = cases.first(where: { $0.enumRawValue != nil }) else { return [:] }
      return reject(
        "semantic.enum.raw-value-without-type",
        "An enum case may declare a raw value only when its enum declares a raw type.",
        explicit.enumRawValue?.span ?? explicit.span)
    }
    if let payload = cases.first(where: { !($0.callableSignature?.parameters.isEmpty ?? true) }) {
      return reject(
        "semantic.enum.raw-associated-value",
        "A raw-value enum case cannot carry associated values.", payload.span)
    }
    if rawType == .string { return resolveStrings(cases) }

    var previous: Int64?
    var owners: [Int64: RawDeclaration] = [:]
    var result: [String: TypedRawValue] = [:]
    for enumCase in cases {
      guard let value = integerValue(enumCase, after: previous) else { return nil }
      guard fits(value, rawType) else {
        return reject(
          "semantic.enum.raw-value-range",
          "Raw value \(value) is outside \(rawType.displayName).",
          enumCase.enumRawValue?.span ?? enumCase.span)
      }
      if let owner = owners[value] {
        return reject(
          "semantic.enum.duplicate-raw-value",
          "Raw value \(value) is already used by case '\(owner.qualifiedName)'.",
          enumCase.enumRawValue?.span ?? enumCase.span)
      }
      previous = value
      owners[value] = enumCase
      result[enumCase.symbolID] = .integer(value)
    }
    return result
  }

  private func resolveStrings(_ cases: [RawDeclaration]) -> [String: TypedRawValue]? {
    var owners: [[UInt32]: RawDeclaration] = [:]
    var result: [String: TypedRawValue] = [:]
    for enumCase in cases {
      let value: String
      switch enumCase.enumRawValue {
      case .none: value = enumCase.name
      case .string(let literal, _): value = literal
      case .some(let expression):
        return reject(
          "semantic.enum.raw-value-expression",
          "A String enum raw value must be a string literal.", expression.span)
      }
      if let refusal = textProfile.literalRefusal(value) {
        return reject(
          refusal.code, "Raw value '\(value)': \(refusal.message)",
          enumCase.enumRawValue?.span ?? enumCase.span)
      }
      let key = value.unicodeScalars.map(\.value)
      if let owner = owners[key] {
        return reject(
          "semantic.enum.duplicate-raw-value",
          "Raw value '\(value)' is already used by case '\(owner.qualifiedName)'.",
          enumCase.enumRawValue?.span ?? enumCase.span)
      }
      owners[key] = enumCase
      result[enumCase.symbolID] = .text(value)
    }
    return result
  }

  private func integerValue(_ enumCase: RawDeclaration, after previous: Int64?) -> Int64? {
    if let expression = enumCase.enumRawValue {
      guard let value = integerLiteral(expression) else {
        return reject(
          "semantic.enum.raw-value-expression",
          "An Int or UInt8 enum raw value must be a decimal integer literal.", expression.span)
      }
      return value
    }
    guard let previous else { return 0 }
    let next = previous.addingReportingOverflow(1)
    guard !next.overflow else {
      return reject(
        "semantic.enum.raw-value-overflow",
        "The implicitly assigned enum raw value overflows Int.", enumCase.span)
    }
    return next.partialValue
  }

  private func integerLiteral(_ expression: ParsedExpression) -> Int64? {
    switch expression {
    case .integer(let value, _): value
    case .unary("-", .integer(let value, _), _): value == Int64.min ? nil : -value
    default: nil
    }
  }

  private func fits(_ value: Int64, _ type: SemanticType) -> Bool {
    switch type {
    case .boundedInteger(bits: 64, signed: true): true
    case .boundedInteger(bits: 8, signed: false): (0...Int64(UInt8.max)).contains(value)
    default: false
    }
  }

  private func reject<T>(_ code: String, _ message: String, _ span: SourceSpan) -> T? {
    sink.reject(code: code, message: message, span: span)
  }
}
