extension ExpressionResolver {
  func resolveMemberAccess(
    base: ParsedExpression, member: String, span: SourceSpan, expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TypedExpression? {
    let valueRoot = Self.dottedRoot(of: base).map { context.bindings[$0] != nil } ?? false
    if rejectGenericMetatypeReference(base, span: span, context: context) { return nil }
    if case .resolved(let value) = resolveTextViewCount(
      base: base, member: member, span: span, expected: expected, context: &context)
    { return value }
    if case .resolved(let value) = resolveClusterMember(
      base: base, member: member, span: span, expected: expected, context: &context)
    { return value }

    if !valueRoot {
      if let value = resolveQualifiedEnumCase(
        base: base, member: member, span: span, expected: expected, context: context)
      { return value }
      if case .identifier(let typeName, _) = base,
        isStandardIntegerMetatype(typeName, span: base.span, context: context),
        let bound = Self.integerBound(typeName: typeName, member: member)
      {
        guard types.requireExpected(bound.type, expected: expected, span: span) else { return nil }
        return TypedExpression(kind: .integerLiteral(bound.value), type: bound.type, span: span)
      }
    }

    guard let receiver = resolveExpression(base, expected: nil, context: &context) else {
      if ["isEmpty", "keys", "count", "length"].contains(member) {
        return invalidMemberBase(member, span: span)
      }
      return unsupportedMember(member, span: span)
    }
    if case .nominal(let ownerID) = receiver.type {
      let target = memberTarget(member, ownerID: ownerID, span: span)
      if target?.kind == .storedProperty || bindings.specifications.contains(span),
        let field = nominals.field(member, of: ownerID)
      {
        guard types.requireExpected(field.type, expected: expected, span: span) else { return nil }
        return TypedExpression(
          kind: .fieldAccess(base: receiver, field: member), type: field.type, span: span)
      }
      if member == "rawValue", let nominal = nominals.type(of: ownerID),
        let rawType = nominal.rawType
      {
        guard nominal.rawValueCases.count == nominal.enumCases.count else {
          return sink.reject(
            code: "semantic.enum.incomplete-raw-mapping",
            message: "Enum '\(nominal.qualifiedName)' does not have a complete raw-value mapping.",
            span: span)
        }
        guard types.requireExpected(rawType, expected: expected, span: span) else { return nil }
        return TypedExpression(
          kind: .enumRawValue(base: receiver, cases: nominal.rawValueCases),
          type: rawType, span: span)
      }
      if let target, target.parentSymbolID == ownerID,
        case .found(let callable) = callables.lookup(target.symbolID),
        callable.declarationKind == .computedProperty, callable.hasReceiver
      {
        return applyCallable(
          callable, receiver: receiver, arguments: [], calleeSpan: nil, span: span,
          expected: expected, context: &context)
      }
    }

    switch member {
    case "isEmpty":
      guard types.requireExpected(.boolean, expected: expected, span: span) else { return nil }
      if receiver.type == .string {
        return TypedExpression(kind: .text(.isEmpty, operands: [receiver]), type: .boolean, span: span)
      }
      if case .set = receiver.type { return emptinessComparison(of: receiver, span: span) }
      if case .dictionary = receiver.type { return emptinessComparison(of: receiver, span: span) }
      return sink.reject(
        code: "semantic.member.invalid-base",
        message: "'.isEmpty' is available only on strings, sets, and dictionaries in the "
          + "verified subset.", span: span)
    case "keys":
      guard case .dictionary(let key, _) = receiver.type,
        types.requireExpected(.set(element: key), expected: expected, span: span)
      else {
        return sink.reject(
          code: "semantic.member.invalid-base",
          message: "'.keys' is available only on dictionaries in the verified subset.", span: span)
      }
      return TypedExpression(kind: .dictionaryKeys(receiver), type: .set(element: key), span: span)
    case "count", "length":
      guard receiver.type.isCountable,
        types.requireExpected(.swiftInt, expected: expected, span: span)
      else { return invalidMemberBase(member, span: span) }
      return textOrSequenceCount(of: receiver, member: member, span: span)
    default:
      return unsupportedMember(member, span: span)
    }
  }

  private func memberTarget(
    _ member: String, ownerID: String, span: SourceSpan
  ) -> RawDeclaration? {
    if bindings.specifications.contains(span) {
      return bindings.memberDeclaration(named: member, of: ownerID)
    }
    guard case .declaration(let target) = bindings.lookup(
      at: span, purpose: .value, writtenName: member) else { return nil }
    return target
  }

  private func invalidMemberBase<T>(_ member: String, span: SourceSpan) -> T? {
    sink.reject(
      code: "semantic.member.invalid-base",
      message: "'.\(member)' is available only on sequences, strings, sets, and dictionaries.",
      span: span)
  }

  private func unsupportedMember<T>(_ member: String, span: SourceSpan) -> T? {
    sink.reject(
      code: "semantic.member.unsupported",
      message: "Member '\(member)' is outside the scalar/sequence subset.", span: span)
  }
}
