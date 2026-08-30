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

    // String text queries are stdlib semantics, not module callables: `s.hasPrefix(p)` and
    // `s.hasSuffix(p)` resolve here when the receiver is a String, and fall through to ordinary
    // instance dispatch otherwise, so a user type may still declare methods with these names.
    if case .member(let base, let member, _) = callee,
      member == "hasPrefix" || member == "hasSuffix",
      let receiver = resolveExpression(base, expected: nil, context: &context)
    {
      if receiver.type == .string {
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
