extension ExpressionResolver {
  func resolveCall(
    callee: ParsedExpression, arguments: [ParsedArgument], span: SourceSpan,
    expected: SemanticType?, context: inout ExpressionContext
  ) -> TypedExpression? {
    let valueRoot = Self.dottedRoot(of: callee).map { context.bindings[$0] != nil } ?? false
    if rejectGenericMetatypeReference(callee, span: span, context: context) { return nil }
    let sourceName = Self.dottedName(of: callee)
    let target: RawDeclaration? = {
      guard !valueRoot,
        case .declaration(let value) = declarationBinding(
          for: callee, purpose: .callable, context: context)
      else { return nil }
      return value
    }()

    if !valueRoot {
      if let value = resolveEnumConstructorCall(
        callee: callee, resolvedTarget: target, arguments: arguments, span: span,
        expected: expected, context: &context)
      { return value }
      if let target, let nominal = nominalConstructionTarget(for: target) {
        return resolveNominalConstruction(
          nominal, selectedTarget: target, arguments: arguments, span: span,
          expected: expected, context: &context)
      }
      if target == nil, case .identifier(let name, _) = callee,
        case .resolved(let value) = resolveTextConversion(
          name, arguments: arguments, span: span, expected: expected, context: &context)
      { return value }
    }

    if case .member(let base, let member, _) = callee,
      ["hasPrefix", "hasSuffix", "prefix", "dropFirst", "dropLast", "contains"].contains(member),
      let receiver = resolveExpression(base, expected: nil, context: &context)
    {
      if case .resolved(let value) = resolveClusterCall(
          receiver: receiver, member: member, arguments: arguments, span: span,
          expected: expected, context: &context)
      { return value }
      if receiver.type == .string, member == "hasPrefix" || member == "hasSuffix" {
        guard requireAffixQueriesAdmitted(member, span: span) else { return nil }
        guard let operand = singleArgument(arguments, type: .string, context: &context),
          types.requireExpected(.boolean, expected: expected, span: span)
        else {
          return sink.reject(
            code: "semantic.call.text-operation",
            message: "'.\(member)' takes one unlabeled String argument and returns Bool.",
            span: span)
        }
        return TypedExpression(
          kind: .text(member == "hasPrefix" ? .hasPrefix : .hasSuffix,
            operands: [receiver, operand]),
          type: .boolean, span: span)
      }
      if member == "contains", let element = containedElementType(of: receiver.type),
        let operand = singleArgument(arguments, type: element, context: &context),
        types.requireExpected(.boolean, expected: expected, span: span)
      {
        return TypedExpression(
          kind: .collectionContains(collection: receiver, element: operand),
          type: .boolean, span: span)
      } else if member == "contains", containedElementType(of: receiver.type) != nil {
        return sink.reject(
          code: "semantic.call.collection-operation",
          message: "'.contains' takes one unlabeled element argument and returns Bool.", span: span)
      }
    }

    if case .member(let base, let member, _) = callee,
      let value = resolveInstanceCall(
        receiver: base, member: member, calleeSpan: callee.span, arguments: arguments,
        span: span, expected: expected, context: &context)
    { return value }
    if valueRoot {
      let root = Self.dottedRoot(of: callee) ?? "<value>"
      return sink.reject(
        code: "semantic.call.value-dispatch-unsupported",
        message: "'\(root)' resolves to a value in this lexical scope, but this call is not a "
          + "supported instance method call.", span: span)
    }
    guard let sourceName else {
      return sink.reject(
        code: "semantic.call.unsupported-callee",
        message: "Only calls to a named function are supported.", span: span)
    }
    return resolveCompilerSelectedCall(
      named: sourceName, target: target, arguments: arguments, calleeSpan: callee.span,
      span: span, expected: expected, context: &context)
  }

  private func singleArgument(
    _ arguments: [ParsedArgument], type: SemanticType, context: inout ExpressionContext
  ) -> TypedExpression? {
    guard arguments.count == 1, arguments[0].label == nil,
      let value = resolveExpression(arguments[0].value, expected: type, context: &context),
      types.requireType(value.type, equals: type, span: value.span)
    else { return nil }
    return value
  }

  private func containedElementType(of type: SemanticType) -> SemanticType? {
    switch type {
    case .set(let element): return element
    case .sequence(let element):
      return StructuralEquality.verdict(
        for: element, nominals: nominals, textProfile: textProfile).isFaithful ? element : nil
    default: return nil
    }
  }

  private func nominalConstructionTarget(for target: RawDeclaration) -> NominalType? {
    if let nominal = nominals.type(of: target.symbolID) { return nominal }
    guard target.kind == .initializer,
      let owner = bindings.nominalDeclaration(owning: target) else { return nil }
    return nominals.type(of: owner.symbolID)
  }
}
