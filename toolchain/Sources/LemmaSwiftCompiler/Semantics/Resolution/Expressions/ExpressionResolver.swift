// Resolves one parsed expression into a typed expression, checking it against the type the
// surrounding code expects. This is the recursive heart of the resolve stage; the switch below is
// the table of contents, and every form with a rule worth a name lives in a sibling file:
// LiteralExpressionResolver, UnaryOperatorResolver, BinaryOperatorResolver, SequenceAccessResolver.

struct ExpressionResolver {
  let sink: DiagnosticSink
  let types: SemanticTypeResolver
  let callables: CallableTable
  let nominals: NominalTable

  /// `expected` is the type context flowing down from the caller. It is what lets an integer
  /// literal adopt a UInt8 parameter's type, and what makes a bare `nil` an error.
  ///
  /// The switch stays whole even though it is long: every arm is one call, so it is already a
  /// table of the expression grammar, and splitting it would only hide which forms exist.
  func resolveExpression(
    _ expression: ParsedExpression,
    expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TypedExpression? {
    switch expression {
    case .boolean(let value, let span):
      guard types.requireExpected(.boolean, expected: expected, span: span) else { return nil }
      return TypedExpression(kind: .booleanLiteral(value), type: .boolean, span: span)
    case .integer(let value, let span):
      return resolveIntegerLiteral(value, span: span, expected: expected)
    case .nilLiteral(let span):
      return resolveNilLiteral(span: span, expected: expected)
    case .identifier(let name, let span):
      return resolveIdentifier(name, span: span, expected: expected, context: &context)
    case .result(let span):
      return resolveResult(span: span, expected: expected, context: &context)
    case .unsupported(let reason, let span):
      sink.diagnostic(code: "semantic.expression.unsupported", message: reason, span: span)
      return nil
    case .sequence(let elements, let span):
      return resolveSequenceLiteral(elements, span: span, expected: expected, context: &context)
    case .unary(let operation, let operand, let span):
      return resolveUnary(
        operation, operand: operand, span: span, expected: expected, context: &context)
    case .binary(let operation, let left, let right, let span):
      return resolveBinary(
        operation, left: left, right: right, span: span, expected: expected, context: &context)
    case .member(let base, let member, let span):
      return resolveMemberAccess(
        base: base, member: member, span: span, expected: expected, context: &context)
    case .subscriptAccess(let sequence, let index, let span):
      return resolveSubscriptAccess(
        sequence: sequence, index: index, span: span, expected: expected, context: &context)
    case .string(_, let span):
      return unimplemented("A string literal", span: span)
    case .implicitMember(let member, let span):
      return resolveImplicitEnumCase(
        member, span: span, expected: expected
      )
    case .closure(_, _, let span):
      return unimplemented("A closure", span: span)
    case .dictionaryLiteral(_, let span):
      return unimplemented("A dictionary literal", span: span)
    case .conditional(let condition, let thenValue, let elseValue, let span):
      return resolveConditional(
        condition: condition, thenValue: thenValue, elseValue: elseValue,
        span: span, expected: expected, context: &context)

    case .quantifier(let quantifier, let binder, let binderType, let body, let span):
      return resolveQuantifier(
        quantifier,
        binder: binder,
        binderType: binderType,
        body: body,
        span: span,
        expected: expected,
        context: &context
      )
    case .call(let callee, let arguments, let span):
      return resolveCall(
        callee: callee, arguments: arguments, span: span, expected: expected, context: &context)
    }
  }

  /// A name has to already be bound in the enclosing lexical scope; the resolver never invents a
  /// binding, so an unknown name is a hard failure rather than a fresh type variable.
  private func resolveIdentifier(
    _ name: String,
    span: SourceSpan,
    expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TypedExpression? {
    guard let binding = context.bindings[name] else {
      sink.diagnostic(
        code: "semantic.name.unresolved",
        message: "Cannot resolve name '\(name)' in this lexical scope.",
        span: span
      )
      return nil
    }
    guard types.requireExpected(binding.type, expected: expected, span: span) else { return nil }
    return TypedExpression(kind: .identifier(name), type: binding.type, span: span)
  }

  /// `\result` names the value being returned, so it only exists where there is one: inside an
  /// ensures contract, on a function that returns something.
  private func resolveResult(
    span: SourceSpan,
    expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TypedExpression? {
    guard context.permitsResult else {
      sink.diagnostic(
        code: "semantic.result.unavailable",
        message: "\\result is only available in an ensures contract.",
        span: span
      )
      return nil
    }
    guard context.returnType != .void else {
      sink.diagnostic(
        code: "semantic.result.void",
        message: "\\result is unavailable for a Void function.",
        span: span
      )
      return nil
    }
    guard types.requireExpected(context.returnType, expected: expected, span: span) else {
      return nil
    }
    return TypedExpression(kind: .result, type: context.returnType, span: span)
  }
}

// MARK: - Enum cases

extension ExpressionResolver {
  /// Swift's `.caseName` spelling receives its enum type from the surrounding expression.
  func resolveImplicitEnumCase(
    _ member: String,
    span: SourceSpan,
    expected: SemanticType?
  ) -> TypedExpression? {
    guard let expected, case .nominal(let symbolID) = expected,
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
        message: "Enum case '.\(member)' requires \(enumCase.parameters.count) associated value(s).",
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
      type: expected,
      span: span
    )
  }

  /// Resolves `Type.caseName`. Nil without a diagnostic means the base is not a declared enum
  /// type, allowing ordinary member lookup to continue.
  func resolveQualifiedEnumCase(
    base: ParsedExpression,
    member: String,
    span: SourceSpan,
    expected: SemanticType?
  ) -> TypedExpression?? {
    guard let typeName = Self.dottedName(of: base),
      let nominal = nominals.lookup(typeName), nominal.isEnumeration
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

  /// Resolves `.caseName(arguments)` and `Type.caseName(arguments)`. Nil without a diagnostic
  /// means the callee is not an enum constructor and ordinary callable resolution should continue.
  func resolveEnumConstructorCall(
    callee: ParsedExpression,
    arguments: [ParsedArgument],
    span: SourceSpan,
    expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TypedExpression?? {
    if case .implicitMember(let member, _) = callee {
      guard let expected, case .nominal(let symbolID) = expected,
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
          expected: expected,
          context: &context
        )
      )
    }

    guard case .member(let base, let member, _) = callee,
      let typeName = Self.dottedName(of: base),
      let nominal = nominals.lookup(typeName), nominal.isEnumeration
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
      guard labelSatisfies(argument.label, expected: parameter.externalName, inContract: context.inContract) else {
        sink.diagnostic(
          code: "semantic.enum-case.argument-label",
          message: labelMismatch(expected: parameter.externalName, found: argument.label),
          span: argument.value.span
        )
        return nil
      }
      guard let typed = resolveExpression(
        argument.value,
        expected: parameter.type,
        context: &context
      ) else { return nil }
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


// MARK: - Calls

extension ExpressionResolver {
  /// A call to another verified function. The callee must already have a signature, its labels
  /// must match, and each argument is resolved against its parameter's type rather than inferred
  /// on its own — which is what lets a bare literal adopt a UInt8 parameter.
  fileprivate func resolveCall(
    callee: ParsedExpression,
    arguments: [ParsedArgument],
    span: SourceSpan,
    expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TypedExpression? {
    if let enumConstructor = resolveEnumConstructorCall(
      callee: callee,
      arguments: arguments,
      span: span,
      expected: expected,
      context: &context
    ) {
      return enumConstructor
    }

    // A nominal call may be a raw enum's synthesized initializer or a struct construction whose
    // complete initializer set is proved memberwise. Both are tried before callable lookup:
    // initializers are semantic type operations, not ordinary verified callables.
    if let name = Self.dottedName(of: callee), let nominal = nominals.lookup(name) {
      if nominal.rawType != nil {
        return resolveRawEnumInitializer(
          nominal,
          arguments: arguments,
          span: span,
          expected: expected,
          context: &context
        )
      }
      return resolveMemberwiseConstructor(
        nominal,
        arguments: arguments,
        span: span,
        expected: expected,
        context: &context
      )
    }

    // An instance method is dispatched on its receiver, and the receiver becomes the leading
    // argument. This is tried before the dotted-name path because `score.remaining` would
    // otherwise match `Score.remaining` by suffix and then fail on arity, with a confusing
    // message about a missing argument the author never had to write.
    if case .member(let base, let member, _) = callee,
      let dispatched = resolveInstanceCall(
        receiver: base, member: member, arguments: arguments, span: span,
        expected: expected, context: &context)
    {
      return dispatched
    }

    guard let name = Self.dottedName(of: callee) else {
      sink.diagnostic(
        code: "semantic.call.unsupported-callee",
        message: "Only calls to a named function are supported.",
        span: span
      )
      return nil
    }

    let callable: Callable
    switch callables.lookup(name) {
    case .found(let match):
      callable = match
    case .unknown:
      sink.diagnostic(
        code: "semantic.call.unknown",
        message: "'\(name)' is not a verified function in this compilation.",
        span: span
      )
      return nil
    case .ambiguous(let candidates):
      sink.diagnostic(
        code: "semantic.call.ambiguous",
        message: "'\(name)' could mean \(candidates.joined(separator: " or ")).",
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

  /// Resolves the compiler-synthesized, failable `Enum(rawValue:)` initializer. Keeping this
  /// separate from ordinary callable lookup prevents an authored overload from being invented
  /// and makes the finite failure case explicit in Typed IR.
  private func resolveRawEnumInitializer(
    _ nominal: NominalType,
    arguments: [ParsedArgument],
    span: SourceSpan,
    expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TypedExpression? {
    guard nominal.isEnumeration, let rawType = nominal.rawType else { return nil }
    guard arguments.count == 1, let argument = arguments.first else {
      sink.diagnostic(
        code: "semantic.enum.raw-initializer-arity",
        message: "'\(nominal.qualifiedName)(rawValue:)' takes exactly one argument.",
        span: span
      )
      return nil
    }
    guard labelSatisfies(argument.label, expected: "rawValue", inContract: context.inContract)
    else {
      sink.diagnostic(
        code: "semantic.enum.raw-initializer-label",
        message: labelMismatch(expected: "rawValue", found: argument.label),
        span: argument.value.span
      )
      return nil
    }
    guard
      let typedRawValue = resolveExpression(
        argument.value,
        expected: rawType,
        context: &context
      )
    else { return nil }
    let resultType = SemanticType.optional(.nominal(symbolID: nominal.symbolID))
    let mappings = nominal.rawValueCases
    guard mappings.count == nominal.enumCases.count else {
      sink.diagnostic(
        code: "semantic.enum.incomplete-raw-mapping",
        message: "Enum '\(nominal.qualifiedName)' does not have a complete raw-value mapping.",
        span: span
      )
      return nil
    }
    guard types.requireExpected(resultType, expected: expected, span: span) else { return nil }
    return TypedExpression(
      kind: .rawEnumInitialization(
        rawValue: typedRawValue,
        cases: mappings
      ),
      type: resultType,
      span: span
    )
  }

  /// Resolves construction only after initializer-set analysis proved that every initializer the
  /// call could select has memberwise semantics. A user-written initializer can validate,
  /// normalize, or replace any argument, so guessing at overload selection would prove a
  /// different program.
  private func resolveMemberwiseConstructor(
    _ nominal: NominalType,
    arguments: [ParsedArgument],
    span: SourceSpan,
    expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TypedExpression? {
    guard !nominal.isEnumeration else {
      sink.diagnostic(
        code: "semantic.enum.invalid-construction",
        message: "Construct enum '\(nominal.qualifiedName)' with one of its cases.",
        span: span
      )
      return nil
    }
    guard nominal.isComplete else {
      sink.diagnostic(
        code: "semantic.constructor.incomplete-type",
        message:
          "'\(nominal.qualifiedName)' does not have a fully representable stored-property shape.",
        span: span
      )
      return nil
    }
    guard nominal.permitsStructuralConstruction else {
      sink.diagnostic(
        code: "semantic.constructor.custom-initializer",
        message:
          "Swift initializer dispatch for '\(nominal.qualifiedName)' is not guaranteed to be "
          + "plain memberwise assignment; only structurally unambiguous construction has "
          + "verified semantics.",
        span: span
      )
      return nil
    }
    guard arguments.count == nominal.fields.count else {
      sink.diagnostic(
        code: "semantic.constructor.arity",
        message:
          "Structural construction of '\(nominal.qualifiedName)' takes "
          + "\(nominal.fields.count) argument(s), not \(arguments.count).",
        span: span
      )
      return nil
    }

    var typedArguments: [TypedExpression] = []
    for (field, argument) in zip(nominal.fields, arguments) {
      guard labelSatisfies(argument.label, expected: field.localName, inContract: context.inContract) else {
        sink.diagnostic(
          code: "semantic.constructor.argument-label",
          message: labelMismatch(expected: field.localName, found: argument.label),
          span: argument.value.span
        )
        return nil
      }
      guard let typed = resolveExpression(
        argument.value,
        expected: field.type,
        context: &context
      ) else { return nil }
      typedArguments.append(typed)
    }

    let resultType = SemanticType.nominal(symbolID: nominal.symbolID)
    guard types.requireExpected(resultType, expected: expected, span: span) else { return nil }
    return TypedExpression(
      kind: .enumCase(
        datatypeSymbolID: nominal.symbolID,
        constructorQualifiedName: nominal.qualifiedName,
        arguments: typedArguments
      ),
      type: resultType,
      span: span
    )
  }

  /// Checks one call against a signature and builds the typed node. A receiver, when present,
  /// fills the leading `self` parameter and is not something the author wrote an argument for —
  /// so it is excluded from arity and label checking.
  func applyCallable(
    _ callable: Callable,
    receiver: TypedExpression?,
    arguments: [ParsedArgument],
    span: SourceSpan,
    expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TypedExpression? {
    let declared = receiver == nil ? callable.parameters : Array(callable.parameters.dropFirst())
    guard declared.count == arguments.count else {
      sink.diagnostic(
        code: "semantic.call.arity",
        message:
          "'\(callable.qualifiedName)' takes \(declared.count) argument(s), "
          + "not \(arguments.count).",
        span: span
      )
      return nil
    }

    var typedArguments: [TypedExpression] = receiver.map { [$0] } ?? []
    for (parameter, argument) in zip(declared, arguments) {
      guard labelSatisfies(argument.label, expected: parameter.externalName, inContract: context.inContract) else {
        sink.diagnostic(
          code: "semantic.call.argument-label",
          message: labelMismatch(expected: parameter.externalName, found: argument.label),
          span: argument.value.span
        )
        return nil
      }
      guard
        let typed = resolveExpression(argument.value, expected: parameter.type, context: &context)
      else { return nil }
      typedArguments.append(typed)
    }

    guard types.requireExpected(callable.returnType, expected: expected, span: span) else {
      return nil
    }
    return TypedExpression(
      kind: .call(
        TypedCall(
          calleeSymbolID: callable.symbolID,
          classification: .verifiedPure,
          arguments: typedArguments
        )
      ),
      type: callable.returnType,
      span: span
    )
  }

  /// Whether a written argument label satisfies the declaration. In a body the label must match:
  /// Swift requires it there, and the lowered call carries exactly what the author wrote. In a
  /// specification the dialect is positional — shared with LemmaScript, which has no argument
  /// labels — so no label is written and the parameter's own external name stands in. Position
  /// already binds each argument to its parameter (Swift fixes argument order), so the label is
  /// a spelling check on the call, never what resolves it.
  private func labelSatisfies(_ label: String?, expected: String?, inContract: Bool) -> Bool {
    label == expected || (inContract && label == nil)
  }

  private func labelMismatch(expected: String?, found: String?) -> String {
    switch (expected, found) {
    case (let expected?, let found?): "Argument label '\(found)' should be '\(expected)'."
    case (let expected?, nil): "Missing argument label '\(expected)'."
    case (nil, let found?): "Extraneous argument label '\(found)'."
    case (nil, nil): "Argument labels do not match."
    }
  }

  /// `WordRules.attemptNumber` from nested member access; nil for anything that is not a plain
  /// dotted name, such as calling the result of another expression.
  private static func dottedName(of expression: ParsedExpression) -> String? {
    switch expression {
    case .identifier(let name, _): name
    case .member(let base, let member, _): dottedName(of: base).map { "\($0).\(member)" }
    default: nil
    }
  }
}


// MARK: - Quantifiers

extension ExpressionResolver {
  /// `forall(i, ...)` / `exists(i, ...)`. The binder ranges over the mathematical integers rather
  /// than a bounded Swift type: a quantified index is not a value the program holds, and the body
  /// is expected to bound it itself, exactly as it reads.
  ///
  /// The binding is visible only while the body resolves, and shadows nothing permanently.
  fileprivate func resolveQuantifier(
    _ quantifier: ParsedQuantifier,
    binder: String,
    binderType spelling: String?,
    body: ParsedExpression,
    span: SourceSpan,
    expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TypedExpression? {
    guard context.inContract else {
      sink.diagnostic(
        code: "semantic.quantifier.outside-contract",
        message: "Quantifiers may appear only in a contract.",
        span: span
      )
      return nil
    }
    guard types.requireExpected(.boolean, expected: expected, span: span) else { return nil }

    guard let binderType = IntegerVerificationType(rawValue: spelling ?? "int") else {
      sink.diagnostic(
        code: "semantic.quantifier.unsupported-binder-type",
        message: "Quantifier binder type '\(spelling ?? "")' is unsupported; use 'int' or 'nat'.",
        span: span
      )
      return nil
    }

    let shadowed = context.bindings[binder]
    context.bindings[binder] = LocalBinding(type: .swiftInt, isMutable: false, span: span)
    defer { context.bindings[binder] = shadowed }

    guard let typedBody = resolveExpression(body, expected: .boolean, context: &context) else {
      return nil
    }
    return TypedExpression(
      kind: .quantifier(
        quantifier == .forAll ? .forAll : .exists,
        binder: binder,
        binderType: binderType,
        body: typedBody
      ),
      type: .boolean,
      span: span
    )
  }
}


// MARK: - Instance dispatch

extension ExpressionResolver {
  /// `receiver.member(...)` where the receiver is a value of a verified struct. Nil — with no
  /// diagnostic — when this is not that shape, so the caller can still try the qualified-name
  /// path; a genuine failure inside the call is reported and returns a resolved-but-nil result.
  fileprivate func resolveInstanceCall(
    receiver: ParsedExpression,
    member: String,
    arguments: [ParsedArgument],
    span: SourceSpan,
    expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TypedExpression?? {
    var probe = context
    guard let typedReceiver = expressionIfNominal(receiver, context: &probe),
      case .nominal(let symbolID) = typedReceiver.type,
      let owner = nominals.qualifiedName(of: symbolID),
      case .found(let callable) = callables.lookup("\(owner).\(member)")
    else { return nil }

    context = probe
    return applyCallable(
      callable,
      receiver: typedReceiver,
      arguments: arguments,
      span: span,
      expected: expected,
      context: &context
    )
  }

  /// Resolves an expression only to learn whether it names a struct value. Diagnostics are
  /// discarded: failing here just means this was not an instance call, and the caller reports
  /// whatever the real problem turns out to be.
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
  /// A form the IR can carry and this stage cannot yet resolve.
  fileprivate func unimplemented(_ description: String, span: SourceSpan) -> TypedExpression? {
    sink.diagnostic(
      code: "semantic.expression.unimplemented",
      message: "\(description) is not supported yet.",
      span: span
    )
    return nil
  }
}


extension ExpressionResolver {
  /// `condition ? thenValue : elseValue`: one value selected by a Bool. The branches agree on
  /// one type — the then-branch resolves under the caller's expected type, and the else-branch
  /// under that same expectation or, failing one, under whatever the then-branch settled on, so
  /// a literal in either arm inherits its context (`flag ? x : 0`). Selection itself carries no
  /// proof obligation: choosing between two already-checked values cannot trap.
  func resolveConditional(
    condition: ParsedExpression,
    thenValue: ParsedExpression,
    elseValue: ParsedExpression,
    span: SourceSpan,
    expected: SemanticType?,
    context: inout ExpressionContext
  ) -> TypedExpression? {
    guard let typedCondition = resolveExpression(condition, expected: .boolean, context: &context)
    else { return nil }
    guard let typedThen = resolveExpression(thenValue, expected: expected, context: &context)
    else { return nil }
    guard
      let typedElse = resolveExpression(
        elseValue, expected: expected ?? typedThen.type, context: &context),
      types.requireType(typedElse.type, equals: typedThen.type, span: typedElse.span)
    else { return nil }
    return TypedExpression(
      kind: .conditional(
        condition: typedCondition, thenValue: typedThen, elseValue: typedElse),
      type: typedThen.type,
      span: span
    )
  }
}
