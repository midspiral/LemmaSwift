// Selects what a call expression names before argument application. Lexical value and generic
// roots are classified before module lookup so shadowing cannot silently change Swift dispatch.

extension ExpressionResolver {
  func resolveCall(
    callee: ParsedExpression,
    arguments: [ParsedArgument],
    span: SourceSpan,
    expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TypedExpression? {
    let rootedInValue = Self.dottedRoot(of: callee).map { context.bindings[$0] != nil } ?? false
    // A callable-local type parameter shadows a module type with the same name. Refuse before
    // enum, nominal-construction, or static-call lookup can claim the expression.
    if rejectGenericMetatypeReference(callee, span: span, context: context) { return nil }

    let sourceName = Self.dottedName(of: callee)
    let resolvedTarget =
      rootedInValue
      ? nil
      : sourceName.flatMap {
        callables.lexicalTarget(for: $0, from: context.callableSymbolID)
      }

    if !rootedInValue {
      if let enumConstructor = resolveEnumConstructorCall(
        callee: callee,
        resolvedName: resolvedTarget,
        arguments: arguments,
        span: span,
        expected: expected,
        context: &context
      ) {
        return enumConstructor
      }

      // A lexical value root suppresses nominal construction just as it does in Swift.
      if let target = resolvedTarget,
        let nominal = nominals.lookupExact(target)
      {
        return resolveNominalConstruction(
          nominal,
          arguments: arguments,
          span: span,
          expected: expected,
          context: &context
        )
      }
    }

    // `Array(s)` and `String(x)` are conversions the subset defines, unless a verified function
    // of that name is in scope, in which case Swift would call it and so does this.
    if !rootedInValue, resolvedTarget == nil, case .identifier(let name, _) = callee,
      case .resolved(let conversion) = resolveTextConversion(
        name, arguments: arguments, span: span, expected: expected, context: &context)
    {
      return conversion
    }

    // String text queries are stdlib semantics, not module callables: `s.hasPrefix(p)`,
    // `s.hasSuffix(p)`, and the cluster calls resolve here when the receiver is a String, and
    // fall through to ordinary instance dispatch otherwise, so a user type may still declare
    // methods with these names.
    if case .member(let base, let member, _) = callee,
      ["hasPrefix", "hasSuffix", "prefix", "dropFirst", "dropLast", "contains"].contains(member),
      let receiver = resolveExpression(base, expected: nil, context: &context)
    {
      if case .resolved(let clusterCall) = resolveClusterCall(
        receiver: receiver, member: member, arguments: arguments, span: span,
        expected: expected, context: &context)
      {
        return clusterCall
      }
      if receiver.type == .string, member == "hasPrefix" || member == "hasSuffix" {
        guard requireAffixQueriesAdmitted(member, span: span) else { return nil }
        guard arguments.count == 1, let argument = arguments.first, argument.label == nil,
          let operand = resolveExpression(argument.value, expected: .string, context: &context),
          types.requireType(operand.type, equals: .string, span: operand.span),
          types.requireExpected(.boolean, expected: expected, span: span)
        else {
          sink.diagnostic(
            code: "semantic.call.text-operation",
            message: "'.\(member)' takes one unlabeled String argument and returns Bool.",
            span: span
          )
          return nil
        }
        return TypedExpression(
          kind: .text(
            member == "hasPrefix" ? .hasPrefix : .hasSuffix,
            operands: [receiver, operand]
          ),
          type: .boolean,
          span: span
        )
      }
    }

    // Membership is likewise stdlib semantics: `c.contains(x)` resolves here when the receiver
    // is a set or an array whose elements compare faithfully, and falls through to instance
    // dispatch otherwise. Dafny's `in` is the model for both.
    if case .member(let base, "contains", _) = callee,
      let receiver = resolveExpression(base, expected: nil, context: &context)
    {
      let elementType: SemanticType? =
        switch receiver.type {
        case .set(let element): element
        case .sequence(let element):
          StructuralEquality.verdict(for: element, nominals: nominals, textProfile: textProfile)
            .isFaithful ? element : nil
        default: nil
        }
      if let elementType {
        guard arguments.count == 1, let argument = arguments.first, argument.label == nil,
          let operand = resolveExpression(argument.value, expected: elementType, context: &context),
          types.requireType(operand.type, equals: elementType, span: operand.span),
          types.requireExpected(.boolean, expected: expected, span: span)
        else {
          sink.diagnostic(
            code: "semantic.call.collection-operation",
            message: "'.contains' takes one unlabeled element argument and returns Bool.",
            span: span
          )
          return nil
        }
        return TypedExpression(
          kind: .collectionContains(collection: receiver, element: operand),
          type: .boolean,
          span: span
        )
      }
    }

    // An instance method is dispatched on its receiver, and the receiver becomes the leading
    // argument. This precedes dotted-name lookup so a value call cannot become a static call.
    if case .member(let base, let member, _) = callee,
      let dispatched = resolveInstanceCall(
        receiver: base,
        member: member,
        arguments: arguments,
        span: span,
        expected: expected,
        context: &context
      )
    {
      return dispatched
    }

    // A failed instance probe rooted in a lexical value cannot fall through to an unrelated
    // module declaration with the same dotted spelling.
    if rootedInValue {
      let root = Self.dottedRoot(of: callee) ?? "<value>"
      sink.diagnostic(
        code: "semantic.call.value-dispatch-unsupported",
        message:
          "'\(root)' resolves to a value in this lexical scope, but this call is not a supported "
          + "instance method call.",
        span: span
      )
      return nil
    }

    guard let name = sourceName else {
      sink.diagnostic(
        code: "semantic.call.unsupported-callee",
        message: "Only calls to a named function are supported.",
        span: span
      )
      return nil
    }

    guard let resolvedTarget else {
      sink.diagnostic(
        code: "semantic.call.unknown",
        message: "'\(name)' is not a verified function in this compilation.",
        span: span
      )
      return nil
    }

    let callable: Callable
    switch callables.lookupResolved(resolvedTarget) {
    case .found(let match):
      callable = match
    case .unknown:
      sink.diagnostic(
        code: "semantic.call.unknown",
        message: "'\(name)' is not a verified function in this compilation.",
        span: span
      )
      return nil
    case .unavailable(let target):
      sink.diagnostic(
        code: "semantic.call.unverified-lexical-target",
        message:
          "'\(name)' resolves to '\(target)', which is not an admitted verified or trusted "
          + "callable.",
        span: span
      )
      return nil
    }

    return applyCallable(
      callable,
      receiver: nil,
      arguments: arguments,
      span: span,
      expected: expected,
      context: &context
    )
  }
}
