extension ExpressionResolver {
  func resolveImplicitEnumCase(
    _ member: String,
    span: SourceSpan,
    expected: SemanticType?
  ) -> TypedExpression? {
    guard let type = types.optionalInjectionSourceType(for: expected),
      case .nominal(let symbolID) = type,
      let nominal = nominals.type(of: symbolID), nominal.isEnumeration
    else {
      return sink.reject(
        "semantic.enum-case.missing-context",
        "Leading-dot enum case '.\(member)' needs an expected enum type.", at: span
      )
    }
    guard let enumCase = nominals.enumCase(member, of: symbolID) else {
      return sink.reject(
        "semantic.enum-case.unknown",
        "Enum '\(nominal.qualifiedName)' has no case named '\(member)'.", at: span
      )
    }
    guard enumCase.parameters.isEmpty else {
      return sink.reject(
        "semantic.enum-case.missing-arguments",
          "Enum case '.\(member)' requires \(enumCase.parameters.count) associated value(s).",
        at: span
      )
    }
    return TypedExpression(
      kind: .enumCase(
        datatypeSymbolID: symbolID,
        constructorQualifiedName: enumCase.qualifiedName,
        arguments: []
      ),
      type: type,
      span: span
    )
  }

  func resolveQualifiedEnumCase(
    base: ParsedExpression,
    member: String,
    span: SourceSpan,
    expected: SemanticType?,
    context: ExpressionContext
  ) -> TypedExpression?? {
    let expression = ParsedExpression.member(base, member, span)
    guard
      case .declaration(let target) = declarationBinding(
        for: expression, purpose: .value, context: context),
      target.kind == .enumCase,
      let ownerID = target.parentSymbolID,
      let nominal = nominals.type(of: ownerID), nominal.isEnumeration
    else { return nil }
    let type = SemanticType.nominal(symbolID: nominal.symbolID)
    guard types.requireExpected(type, expected: expected, span: span) else { return .some(nil) }
    guard let enumCase = nominals.enumCase(member, of: nominal.symbolID) else {
      return .some(sink.reject(
        "semantic.enum-case.unknown",
        "Enum '\(nominal.qualifiedName)' has no case named '\(member)'.", at: span))
    }
    guard enumCase.parameters.isEmpty else {
      return .some(sink.reject(
        "semantic.enum-case.missing-arguments",
          "Enum case '\(nominal.qualifiedName).\(member)' requires "
          + "\(enumCase.parameters.count) associated value(s).",
        at: span))
    }
    return .some(
      TypedExpression(
        kind: .enumCase(
          datatypeSymbolID: nominal.symbolID,
          constructorQualifiedName: enumCase.qualifiedName,
          arguments: []
        ),
        type: type,
        span: span
      )
    )
  }
}
