// Payload-bearing enum construction is call-shaped but not an ordinary callable: the nominal
// table owns its arity, labels, parameter types, and result constructor identity.

extension ExpressionResolver {
  /// Nil without a diagnostic means the callee is not an enum constructor and ordinary callable
  /// resolution should continue.
  func resolveEnumConstructorCall(
    callee: ParsedExpression,
    resolvedName: String?,
    arguments: [ParsedArgument],
    span: SourceSpan,
    expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TypedExpression?? {
    if case .implicitMember(let member, _) = callee {
      guard let type = types.optionalInjectionSourceType(for: expected),
        case .nominal(let symbolID) = type,
        let nominal = nominals.type(of: symbolID), nominal.isEnumeration
      else {
        sink.diagnostic(
          code: "semantic.enum-case.missing-context",
          message: "Leading-dot enum constructor '.\(member)' needs an expected enum type.",
          span: span
        )
        return .some(nil)
      }
      return .some(
        resolveEnumConstructor(
          member: member,
          nominal: nominal,
          arguments: arguments,
          span: span,
          expected: type,
          context: &context
        )
      )
    }

    guard let resolvedName else { return nil }
    let components = resolvedName.split(separator: ".").map(String.init)
    guard components.count > 1 else { return nil }
    let member = components.last ?? ""
    let typeName = components.dropLast().joined(separator: ".")
    guard let nominal = nominals.lookupExact(typeName), nominal.isEnumeration
    else { return nil }
    // An enum can also own verified static methods. Claim this call as construction only when the
    // member is actually a case; otherwise ordinary callable lookup must get its chance.
    guard nominals.enumCase(member, of: nominal.symbolID) != nil else { return nil }
    return .some(
      resolveEnumConstructor(
        member: member,
        nominal: nominal,
        arguments: arguments,
        span: span,
        expected: expected,
        context: &context
      )
    )
  }

  private func resolveEnumConstructor(
    member: String,
    nominal: NominalType,
    arguments: [ParsedArgument],
    span: SourceSpan,
    expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TypedExpression? {
    guard let enumCase = nominals.enumCase(member, of: nominal.symbolID) else {
      sink.diagnostic(
        code: "semantic.enum-case.unknown",
        message: "Enum '\(nominal.qualifiedName)' has no case named '\(member)'.",
        span: span
      )
      return nil
    }
    guard !enumCase.parameters.isEmpty else {
      sink.diagnostic(
        code: "semantic.enum-case.unexpected-call",
        message:
          "Payload-free enum case '\(enumCase.qualifiedName)' is a value and must not be called.",
        span: span
      )
      return nil
    }
    guard enumCase.parameters.count == arguments.count else {
      sink.diagnostic(
        code: "semantic.enum-case.arity",
        message:
          "Enum case '\(enumCase.qualifiedName)' takes \(enumCase.parameters.count) "
          + "associated value(s), not \(arguments.count).",
        span: span
      )
      return nil
    }

    var typedArguments: [TypedExpression] = []
    for (parameter, argument) in zip(enumCase.parameters, arguments) {
      guard
        CallableArgumentLabels.matches(
          argument.label,
          expected: parameter.externalName,
          inContract: context.inContract
        )
      else {
        sink.diagnostic(
          code: "semantic.enum-case.argument-label",
          message: CallableArgumentLabels.mismatch(
            expected: parameter.externalName,
            found: argument.label
          ),
          span: argument.value.span
        )
        return nil
      }
      guard
        let typed = resolveExpression(
          argument.value,
          expected: parameter.type,
          context: &context
        )
      else { return nil }
      typedArguments.append(typed)
    }

    let resultType = SemanticType.nominal(symbolID: nominal.symbolID)
    guard types.requireExpected(resultType, expected: expected, span: span) else { return nil }
    return TypedExpression(
      kind: .enumCase(
        datatypeSymbolID: nominal.symbolID,
        constructorQualifiedName: enumCase.qualifiedName,
        arguments: typedArguments
      ),
      type: resultType,
      span: span
    )
  }
}
