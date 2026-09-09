extension ExpressionResolver {
  /// Outer nil means the callee is not an enum case; inner nil means a matched case failed.
  func resolveEnumConstructorCall(
    callee: ParsedExpression, resolvedTarget: RawDeclaration?, arguments: [ParsedArgument],
    span: SourceSpan, expected: SemanticType?, context: inout ExpressionContext
  ) -> TypedExpression?? {
    if case .implicitMember(let member, _) = callee {
      guard let type = types.optionalInjectionSourceType(for: expected),
        case .nominal(let id) = type, let nominal = nominals.type(of: id), nominal.isEnumeration
      else {
        return .some(sink.reject(
          code: "semantic.enum-case.missing-context",
          message: "Leading-dot enum constructor '.\(member)' needs an expected enum type.",
          span: span))
      }
      return .some(resolveEnumConstructor(
        member, nominal: nominal, arguments: arguments, span: span,
        expected: type, context: &context))
    }
    guard let target = resolvedTarget, target.kind == .enumCase,
      let ownerID = target.parentSymbolID, let nominal = nominals.type(of: ownerID),
      nominal.isEnumeration else { return nil }
    return .some(resolveEnumConstructor(
      target.name, nominal: nominal, arguments: arguments, span: span,
      expected: expected, context: &context))
  }

  private func resolveEnumConstructor(
    _ member: String, nominal: NominalType, arguments: [ParsedArgument], span: SourceSpan,
    expected: SemanticType?, context: inout ExpressionContext
  ) -> TypedExpression? {
    guard let enumCase = nominals.enumCase(member, of: nominal.symbolID) else {
      return sink.reject(
        code: "semantic.enum-case.unknown",
        message: "Enum '\(nominal.qualifiedName)' has no case named '\(member)'.", span: span)
    }
    guard !enumCase.parameters.isEmpty else {
      return sink.reject(
        code: "semantic.enum-case.unexpected-call",
        message: "Payload-free enum case '\(enumCase.qualifiedName)' is a value and must not be called.",
        span: span)
    }
    guard enumCase.parameters.count == arguments.count else {
      return sink.reject(
        code: "semantic.enum-case.arity",
        message: "Enum case '\(enumCase.qualifiedName)' takes \(enumCase.parameters.count) "
          + "associated value(s), not \(arguments.count).", span: span)
    }
    var values: [TypedExpression] = []
    for (parameter, argument) in zip(enumCase.parameters, arguments) {
      guard CallableArgumentLabels.matches(
        argument.label, expected: parameter.externalName, inContract: context.inContract)
      else {
        return sink.reject(
          code: "semantic.enum-case.argument-label",
          message: CallableArgumentLabels.mismatch(
            expected: parameter.externalName, found: argument.label), span: argument.value.span)
      }
      guard let value = resolveExpression(
        argument.value, expected: parameter.type, context: &context) else { return nil }
      values.append(value)
    }
    let result = SemanticType.nominal(symbolID: nominal.symbolID)
    guard types.requireExpected(result, expected: expected, span: span) else { return nil }
    return TypedExpression(
      kind: .enumCase(
        datatypeSymbolID: nominal.symbolID,
        constructorQualifiedName: enumCase.qualifiedName,
        arguments: values),
      type: result, span: span)
  }
}
