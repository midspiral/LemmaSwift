extension ExpressionResolver {
  /// Outer nil means "not instance dispatch"; inner nil means a matched call failed.
  func resolveInstanceCall(
    receiver: ParsedExpression, member: String, calleeSpan: SourceSpan,
    arguments: [ParsedArgument], span: SourceSpan, expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TypedExpression?? {
    var probe = context
    guard let receiver = nominalIdentifier(receiver, context: &probe),
      case .nominal(let ownerID) = receiver.type else { return nil }
    let target = memberTarget(
      member, ownerID: ownerID, span: calleeSpan, purpose: .callable,
      from: context.callableSymbolID)
    guard let target, target.parentSymbolID == ownerID,
      case .found(let callable) = callables.lookup(target.symbolID),
      callable.declarationKind == .instanceMethod, callable.hasReceiver else { return nil }
    context = probe
    return applyCallable(
      callable, receiver: receiver, arguments: arguments, calleeSpan: calleeSpan,
      span: span, expected: expected, context: &context)
  }

  func resolveImplicitSelfValue(
    _ member: String, span: SourceSpan, expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TypedExpression?? {
    guard let receiver = implicitSelf(at: span, context: context),
      case .nominal(let ownerID) = receiver.type else { return nil }
    let target = memberTarget(
      member, ownerID: ownerID, span: span, purpose: .value,
      from: context.callableSymbolID)
    if target?.kind == .storedProperty, target?.parentSymbolID == ownerID,
      let field = nominals.field(member, of: ownerID)
    {
      guard types.requireExpected(field.type, expected: expected, span: span) else {
        return .some(nil)
      }
      return .some(TypedExpression(
        kind: .fieldAccess(base: receiver, field: member), type: field.type, span: span))
    }
    guard let target, target.kind == .computedProperty, target.parentSymbolID == ownerID,
      case .found(let callable) = callables.lookup(target.symbolID),
      callable.declarationKind == .computedProperty, callable.hasReceiver else { return nil }
    return .some(applyCallable(
      callable, receiver: receiver, arguments: [], calleeSpan: nil,
      span: span, expected: expected, context: &context))
  }

  private func memberTarget(
    _ member: String, ownerID: String, span: SourceSpan, purpose: CompilerBindingPurpose,
    from callableID: String
  ) -> RawDeclaration? {
    if bindings.specifications.contains(span) {
      if case .callable = purpose {
        return bindings.memberDeclaration(named: member, of: ownerID)
      }
      return bindings.specificationDeclaration(named: member, from: callableID, at: span)
    }
    guard case .declaration(let target) = bindings.lookup(
      at: span, purpose: purpose, writtenName: member) else { return nil }
    return target
  }

  private func implicitSelf(
    at span: SourceSpan, context: ExpressionContext
  ) -> TypedExpression? {
    guard let binding = context.bindings["self"], case .nominal = binding.type else { return nil }
    return TypedExpression(kind: .identifier("self"), type: binding.type, span: span)
  }

  private func nominalIdentifier(
    _ expression: ParsedExpression, context: inout ExpressionContext
  ) -> TypedExpression? {
    guard case .identifier(let name, _) = expression, let binding = context.bindings[name],
      case .nominal = binding.type else { return nil }
    return TypedExpression(kind: .identifier(name), type: binding.type, span: expression.span)
  }
}

extension ExpressionResolver {
  func resolveSubscriptAccess(
    sequence: ParsedExpression, index: ParsedExpression, span: SourceSpan,
    expected: SemanticType?, context: inout ExpressionContext
  ) -> TypedExpression? {
    guard let base = resolveExpression(sequence, expected: nil, context: &context) else {
      return sink.reject(
        code: "semantic.subscript.invalid",
        message: "Subscripts require a sequence or dictionary base.", span: span)
    }
    if case .dictionary(let keyType, let valueType) = base.type {
      guard let key = resolveExpression(index, expected: keyType, context: &context),
        types.requireType(key.type, equals: keyType, span: key.span),
        types.requireExpected(.optional(valueType), expected: expected, span: span)
      else { return nil }
      return TypedExpression(
        kind: .dictionaryLookup(dictionary: base, key: key, default: nil),
        type: .optional(valueType), span: span)
    }
    guard case .sequence(let element) = base.type,
      let index = resolveExpression(index, expected: .swiftInt, context: &context),
      types.requireType(index.type, equals: .swiftInt, span: index.span),
      types.requireExpected(element, expected: expected, span: span)
    else {
      return sink.reject(
        code: "semantic.subscript.invalid",
        message: "Subscripts require a sequence and an Int index, or a dictionary and a key.",
        span: span)
    }
    return TypedExpression(
      kind: .subscriptAccess(sequence: base, index: index), type: element, span: span)
  }
}
