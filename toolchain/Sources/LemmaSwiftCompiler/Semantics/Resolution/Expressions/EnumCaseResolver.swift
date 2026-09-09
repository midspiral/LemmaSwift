// Resolves payload-free enum values. Leading-dot values take their type from context; qualified
// values name their nominal type directly before ordinary member lookup gets a chance.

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
      sink.diagnostic(
        code: "semantic.enum-case.missing-context",
        message: "Leading-dot enum case '.\(member)' needs an expected enum type.",
        span: span
      )
      return nil
    }
    guard let enumCase = nominals.enumCase(member, of: symbolID) else {
      sink.diagnostic(
        code: "semantic.enum-case.unknown",
        message: "Enum '\(nominal.qualifiedName)' has no case named '\(member)'.",
        span: span
      )
      return nil
    }
    guard enumCase.parameters.isEmpty else {
      sink.diagnostic(
        code: "semantic.enum-case.missing-arguments",
        message:
          "Enum case '.\(member)' requires \(enumCase.parameters.count) associated value(s).",
        span: span
      )
      return nil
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

  /// Nil without a diagnostic means the base is not a declared enum type, allowing ordinary
  /// member lookup to continue.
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
      sink.diagnostic(
        code: "semantic.enum-case.unknown",
        message: "Enum '\(nominal.qualifiedName)' has no case named '\(member)'.",
        span: span
      )
      return .some(nil)
    }
    guard enumCase.parameters.isEmpty else {
      sink.diagnostic(
        code: "semantic.enum-case.missing-arguments",
        message:
          "Enum case '\(nominal.qualifiedName).\(member)' requires "
          + "\(enumCase.parameters.count) associated value(s).",
        span: span
      )
      return .some(nil)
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
