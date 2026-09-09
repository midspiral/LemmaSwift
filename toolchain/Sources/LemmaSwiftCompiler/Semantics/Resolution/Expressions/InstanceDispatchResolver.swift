// Instance dispatch is a narrow probe over lexical nominal values. A failed probe is silent so
// ordinary qualified-name lookup can report the real error; a matched receiver becomes `self`.

extension ExpressionResolver {
  /// `receiver.member(...)` where the receiver is a value of a verified nominal. Nil — with no
  /// diagnostic — when this is not that shape; a genuine failure inside the call is reported and
  /// returns a resolved-but-nil result.
  func resolveInstanceCall(
    receiver: ParsedExpression,
    member: String,
    calleeSpan: SourceSpan,
    arguments: [ParsedArgument],
    span: SourceSpan,
    expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TypedExpression?? {
    var probe = context
    guard let typedReceiver = expressionIfNominal(receiver, context: &probe),
      case .nominal(let symbolID) = typedReceiver.type
    else { return nil }
    let target: RawDeclaration? = {
      if bindings.specifications.contains(calleeSpan) {
        return bindings.memberDeclaration(named: member, of: symbolID)
      }
      guard
        case .declaration(let declaration) = bindings.lookup(
          at: calleeSpan, purpose: .callable)
      else { return nil }
      return declaration
    }()
    guard let target,
      target.parentSymbolID == symbolID,
      case .found(let callable) = callables.lookup(target.symbolID),
      callable.declarationKind == .instanceMethod,
      callable.hasReceiver
    else { return nil }

    context = probe
    return applyCallable(
      callable,
      receiver: typedReceiver,
      arguments: arguments,
      calleeSpan: calleeSpan,
      span: span,
      expected: expected,
      context: &context
    )
  }

  /// Resolves a bare value name through Swift's implicit `self` after ordinary lexical bindings
  /// have had their chance. Stored fields remain field projections; a selected computed property
  /// becomes a call with `self` as its leading argument.
  func resolveImplicitSelfValue(
    _ member: String,
    span: SourceSpan,
    expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TypedExpression?? {
    guard let receiver = implicitSelfExpression(at: span, context: context),
      case .nominal(let symbolID) = receiver.type
    else { return nil }

    let target: RawDeclaration? = {
      if let specification = bindings.specificationDeclaration(
        named: member, from: context.callableSymbolID, at: span)
      {
        return specification
      }
      guard
        case .declaration(let declaration) = bindings.lookup(
          at: span, purpose: .value, writtenName: member)
      else { return nil }
      return declaration
    }()

    if target?.kind == .storedProperty, target?.parentSymbolID == symbolID,
      let field = nominals.field(member, of: symbolID)
    {
      guard types.requireExpected(field.type, expected: expected, span: span) else {
        return .some(nil)
      }
      return .some(
        TypedExpression(
          kind: .fieldAccess(base: receiver, field: member),
          type: field.type,
          span: span
        )
      )
    }

    guard let target, target.kind == .computedProperty,
      target.parentSymbolID == symbolID,
      case .found(let callable) = callables.lookup(target.symbolID),
      callable.declarationKind == .computedProperty,
      callable.hasReceiver
    else { return nil }
    return .some(
      applyCallable(
        callable,
        receiver: receiver,
        arguments: [],
        calleeSpan: nil,
        span: span,
        expected: expected,
        context: &context
      )
    )
  }

  private func implicitSelfExpression(
    at span: SourceSpan,
    context: ExpressionContext
  ) -> TypedExpression? {
    guard let binding = context.bindings["self"], case .nominal = binding.type else { return nil }
    return TypedExpression(kind: .identifier("self"), type: binding.type, span: span)
  }

  /// Resolves only the identifier shape that can be an admitted immutable receiver. Failing here
  /// means this was not an instance call, so no diagnostic is emitted by the probe.
  private func expressionIfNominal(
    _ expression: ParsedExpression,
    context: inout ExpressionContext
  ) -> TypedExpression? {
    guard case .identifier(let name, _) = expression,
      let binding = context.bindings[name],
      case .nominal = binding.type
    else { return nil }
    return TypedExpression(kind: .identifier(name), type: binding.type, span: expression.span)
  }
}

extension ExpressionResolver {
  func resolveSubscriptAccess(
    sequence: ParsedExpression,
    index: ParsedExpression,
    span: SourceSpan,
    expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TypedExpression? {
    guard let typedSequence = resolveExpression(sequence, expected: nil, context: &context) else {
      sink.diagnostic(
        code: "semantic.subscript.invalid",
        message: "Subscripts require a sequence or dictionary base.", span: span)
      return nil
    }
    if case .dictionary(let keyType, let valueType) = typedSequence.type {
      guard let typedKey = resolveExpression(index, expected: keyType, context: &context),
        types.requireType(typedKey.type, equals: keyType, span: typedKey.span),
        types.requireExpected(.optional(valueType), expected: expected, span: span)
      else { return nil }
      return TypedExpression(
        kind: .dictionaryLookup(dictionary: typedSequence, key: typedKey, default: nil),
        type: .optional(valueType), span: span)
    }
    guard case .sequence(let elementType) = typedSequence.type,
      let typedIndex = resolveExpression(index, expected: .swiftInt, context: &context),
      types.requireType(typedIndex.type, equals: .swiftInt, span: typedIndex.span),
      types.requireExpected(elementType, expected: expected, span: span)
    else {
      sink.diagnostic(
        code: "semantic.subscript.invalid",
        message: "Subscripts require a sequence and an Int index, or a dictionary and a key.",
        span: span)
      return nil
    }
    return TypedExpression(
      kind: .subscriptAccess(sequence: typedSequence, index: typedIndex),
      type: elementType, span: span)
  }
}
