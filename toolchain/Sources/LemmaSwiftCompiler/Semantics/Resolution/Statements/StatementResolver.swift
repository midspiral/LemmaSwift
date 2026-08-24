// Resolves a parsed function body into typed statements, threading the lexical scope through
// so each local declaration is visible to the statements that follow it.
// The return shape of the finished body is decided separately, in BodyReturnRules.swift.

struct StatementResolver {
  let sink: DiagnosticSink
  let types: SemanticTypeResolver
  let expressions: ExpressionResolver

  /// A statement that fails to resolve is skipped rather than aborting the block, so one
  /// broken line does not hide the rest of the body's errors.
  func resolveStatements(
    _ statements: [ParsedStatement],
    context: inout ExpressionContext
  ) -> [TypedStatement] {
    var results: [TypedStatement] = []
    for statement in statements {
      guard let resolved = resolveStatement(statement, context: &context) else { continue }
      results.append(resolved)
    }
    return results
  }

  /// Returns nil for a statement that failed to resolve; the failing arm has already
  /// reported why.
  private func resolveStatement(
    _ statement: ParsedStatement,
    context: inout ExpressionContext
  ) -> TypedStatement? {
    switch statement {
    case .forLoop(let binder, let head, let invariants, let decreases, let body, let span):
      return resolveForLoop(
        binder: binder, head: head, invariants: invariants, decreases: decreases,
        body: body, span: span, context: &context)
    case .repeatLoop(_, _, _, _, let span):
      return unimplemented("A 'repeat' loop", span: span)
    case .switchStatement(let subject, let cases, let defaultBody, let defaultSpan, let span):
      return resolveSwitch(
        subject: subject,
        cases: cases,
        defaultBody: defaultBody,
        defaultSpan: defaultSpan,
        span: span,
        context: &context
      )
    case .throwStatement(let span):
      return unimplemented("A 'throw'", span: span)
    case .havoc(_, _, _, _, let span):
      return unimplemented("'//@ havoc'", span: span)
    case .ghostBinding(_, _, _, _, let span):
      return unimplemented("A ghost binding", span: span)
    case .ghostAssignment(_, _, let span):
      return unimplemented("A ghost assignment", span: span)
    case .reveal(_, let span):
      return unimplemented("'//@ reveal'", span: span)

    case .proofStep(let step, let claim, let span):
      guard let typedClaim = resolveAsSpecification(claim, context: &context) else { return nil }
      return .proofStep(step == .assert ? .assert : .assume, typedClaim, span)

    case .whileLoop(let condition, let invariants, let decreases, let body, let span):
      return resolveWhileLoop(
        condition: condition,
        invariants: invariants,
        decreases: decreases,
        body: body,
        span: span,
        context: &context
      )
    case .local(let name, _, _, _, let span) where ReservedNames.isReserved(name):
      sink.diagnostic(
        code: "semantic.name.reserved", message: ReservedNames.message(for: name), span: span)
      return nil

    case .local(let name, let isMutable, let annotation, let initializer, let span):
      return resolveLocalDeclaration(
        name: name, isMutable: isMutable, annotation: annotation,
        initializer: initializer, span: span, context: &context
      )
    case .assignment(let name, let value, let span):
      return resolveAssignment(name: name, value: value, span: span, context: &context)
    case .ifElse(let condition, let thenBody, let elseBody, let span):
      return resolveIfElse(
        condition: condition, thenBody: thenBody, elseBody: elseBody, span: span, context: &context
      )
    case .return(let expression, let span):
      return resolveReturn(expression, span: span, context: &context)
    case .expression(let expression):
      return resolveBareExpression(expression, context: &context)
    }
  }

  /// An annotated type wins over the initializer's; without an annotation the initializer's
  /// type becomes the local's, and the equality check is then trivially satisfied.
  private func resolveLocalDeclaration(
    name: String,
    isMutable: Bool,
    annotation: RawTypeReference?,
    initializer: ParsedExpression,
    span: SourceSpan,
    context: inout ExpressionContext
  ) -> TypedStatement? {
    guard context.bindings[name] == nil else {
      sink.diagnostic(
        code: "semantic.local.duplicate-name",
        message: "Local name '\(name)' is already in scope.",
        span: span
      )
      return nil
    }
    let annotatedType = annotation.flatMap { types.resolveType($0, span: span) }
    guard let typedInitializer = expressions.resolveExpression(
      initializer,
      expected: annotatedType,
      context: &context
    ) else { return nil }
    let type = annotatedType ?? typedInitializer.type
    guard types.requireType(typedInitializer.type, equals: type, span: typedInitializer.span) else { return nil }
    context.bindings[name] = LocalBinding(type: type, isMutable: isMutable, span: span)
    let local = TypedLocalDeclaration(
      name: name,
      type: type,
      integerType: context.integerRefinements[name],
      isMutable: isMutable,
      initializer: typedInitializer,
      span: span
    )
    return .local(local)
  }

  private func resolveAssignment(
    name: String,
    value: ParsedExpression,
    span: SourceSpan,
    context: inout ExpressionContext
  ) -> TypedStatement? {
    guard let binding = context.bindings[name] else {
      sink.diagnostic(
        code: "semantic.assignment.unknown-name",
        message: "Cannot assign to unknown name '\(name)'.",
        span: span
      )
      return nil
    }
    guard binding.isMutable else {
      sink.diagnostic(
        code: "semantic.assignment.immutable",
        message: "Cannot assign to immutable binding '\(name)'.",
        span: span
      )
      return nil
    }
    guard let typedValue = expressions.resolveExpression(value, expected: binding.type, context: &context),
      types.requireType(typedValue.type, equals: binding.type, span: typedValue.span)
    else { return nil }
    return .assignment(name: name, value: typedValue, span: span)
  }

  private func resolveIfElse(
    condition: ParsedExpression,
    thenBody: [ParsedStatement],
    elseBody: [ParsedStatement],
    span: SourceSpan,
    context: inout ExpressionContext
  ) -> TypedStatement? {
    guard let typedCondition = expressions.resolveExpression(
      condition,
      expected: .boolean,
      context: &context
    ), types.requireType(typedCondition.type, equals: .boolean, span: typedCondition.span)
    else { return nil }
    // Each branch resolves against its own copy of the scope so a binding declared in
    // one branch cannot leak into the other, or out past the `if`.
    var thenContext = context
    var elseContext = context
    let typedThen = resolveStatements(thenBody, context: &thenContext)
    let typedElse = resolveStatements(elseBody, context: &elseContext)
    return .ifElse(
      condition: typedCondition,
      thenBody: typedThen,
      elseBody: typedElse,
      span: span
    )
  }

  /// Resolves an enum switch and proves its source arms exhaustive before a match
  /// reaches lowering. Each arm gets its own lexical scope, just like an `if` branch.
  private func resolveSwitch(
    subject: ParsedExpression,
    cases: [ParsedCase],
    defaultBody: [ParsedStatement]?,
    defaultSpan: SourceSpan?,
    span: SourceSpan,
    context: inout ExpressionContext
  ) -> TypedStatement? {
    guard let typedSubject = expressions.resolveExpression(subject, expected: nil, context: &context),
      case .nominal(let symbolID) = typedSubject.type,
      let nominal = types.nominals.type(of: symbolID), nominal.isEnumeration
    else {
      sink.diagnostic(
        code: "semantic.switch.non-enum",
        message: "A verified switch subject must be a supported enum value.",
        span: subject.span
      )
      return nil
    }

    let declaredNames = Set(
      nominal.enumCases.compactMap {
        $0.qualifiedName.split(separator: ".").last.map(String.init)
      }
    )
    var covered: Set<String> = []
    var arms: [TypedMatchArm] = []
    for item in cases {
      var constructors: [String] = []
      var resolvedBindings: [TypedCaseBinding] = []
      var bindingNames: Set<String> = []
      var armIsValid = true
      var reportedGroupedAssociatedPattern = false
      for pattern in item.patterns {
        if let typeName = pattern.typeName {
          guard let patternType = types.nominals.lookup(typeName),
            patternType.symbolID == symbolID
          else {
            sink.diagnostic(
              code: "semantic.switch.wrong-enum",
              message:
                "Qualified case '\(typeName).\(pattern.caseName)' does not belong to "
                + "'\(nominal.qualifiedName)'.",
              span: pattern.span
            )
            armIsValid = false
            continue
          }
        }
        guard declaredNames.contains(pattern.caseName),
          let enumCase = types.nominals.enumCase(pattern.caseName, of: symbolID)
        else {
          sink.diagnostic(
            code: "semantic.switch.unknown-case",
            message: "Enum '\(nominal.qualifiedName)' has no case named '\(pattern.caseName)'.",
            span: pattern.span
          )
          armIsValid = false
          continue
        }
        if item.patterns.count > 1, !enumCase.parameters.isEmpty {
          if !reportedGroupedAssociatedPattern {
            sink.diagnostic(
              code: "semantic.switch.grouped-associated-pattern",
              message:
                "Grouped cases with associated-value bindings are outside the current "
                + "verification subset.",
              span: item.span
            )
            reportedGroupedAssociatedPattern = true
          }
          armIsValid = false
          continue
        }
        if pattern.bindings != nil, enumCase.parameters.isEmpty {
          sink.diagnostic(
            code: "semantic.switch.unexpected-associated-pattern",
            message:
              "Payload-free enum case '.\(pattern.caseName)' must not have an associated-value "
              + "pattern.",
            span: pattern.span
          )
          armIsValid = false
          continue
        }
        guard covered.insert(pattern.caseName).inserted else {
          sink.diagnostic(
            code: "semantic.switch.duplicate-case",
            message: "Enum case '.\(pattern.caseName)' appears more than once in this switch.",
            span: pattern.span
          )
          armIsValid = false
          continue
        }
        let parsedBindings = pattern.bindings ?? []
        guard parsedBindings.count == enumCase.parameters.count else {
          sink.diagnostic(
            code: "semantic.switch.associated-arity",
            message:
              "Enum case '.\(pattern.caseName)' carries \(enumCase.parameters.count) "
              + "associated value(s), but the pattern has \(parsedBindings.count).",
            span: pattern.span
          )
          armIsValid = false
          continue
        }

        var patternBindings: [TypedCaseBinding] = []
        var patternIsValid = true
        for (index, pair) in zip(parsedBindings, enumCase.parameters).enumerated() {
          let (binding, parameter) = pair
          if let label = binding.label, label != parameter.externalName {
            sink.diagnostic(
              code: "semantic.switch.associated-label",
              message:
                "Associated-value label '\(label)' does not match "
                + "'\(parameter.externalName ?? "_")'.",
              span: binding.span
            )
            patternIsValid = false
            continue
          }
          if let name = binding.name {
            if ReservedNames.isReserved(name) {
              sink.diagnostic(
                code: "semantic.name.reserved",
                message: ReservedNames.message(for: name),
                span: binding.span
              )
              patternIsValid = false
              continue
            }
            guard bindingNames.insert(name).inserted else {
              sink.diagnostic(
                code: "semantic.switch.duplicate-binding",
                message: "Switch binding '\(name)' appears more than once in this pattern.",
                span: binding.span
              )
              patternIsValid = false
              continue
            }
          }
          patternBindings.append(
            TypedCaseBinding(name: binding.name, fieldIndex: index, type: parameter.type)
          )
        }
        guard patternIsValid, patternBindings.count == parsedBindings.count else {
          armIsValid = false
          continue
        }
        constructors.append(enumCase.qualifiedName)
        resolvedBindings += patternBindings
      }
      var armContext = context
      for binding in resolvedBindings {
        guard let name = binding.name else { continue }
        armContext.bindings[name] = LocalBinding(
          type: binding.type,
          isMutable: false,
          span: item.span
        )
      }
      let body = resolveStatements(item.body, context: &armContext)
      if armIsValid, !constructors.isEmpty {
        arms.append(
          TypedMatchArm(
            constructorQualifiedNames: constructors,
            bindings: resolvedBindings,
            body: body,
            span: item.span
          )
        )
      }
    }

    if let defaultBody {
      var armContext = context
      arms.append(
        TypedMatchArm(
          constructorQualifiedNames: [],
          bindings: [],
          body: resolveStatements(defaultBody, context: &armContext),
          span: defaultSpan ?? span
        )
      )
    } else {
      let missing = declaredNames.subtracting(covered).sorted()
      if !missing.isEmpty {
        sink.diagnostic(
          code: "semantic.switch.non-exhaustive",
          message: "Switch over '\(nominal.qualifiedName)' is missing: "
            + missing.map { ".\($0)" }.joined(separator: ", ") + ".",
          span: span
        )
      }
    }
    return .match(subject: typedSubject, arms: arms, span: span)
  }

  /// Kept whole: the arms are precedence-ordered, and the two wildcard arms only mean
  /// "non-Void" because the `.void` arms are matched first. Splitting or reordering them
  /// would silently change which diagnostic a return statement gets.
  private func resolveReturn(
    _ expression: ParsedExpression?,
    span: SourceSpan,
    context: inout ExpressionContext
  ) -> TypedStatement? {
    switch (context.returnType, expression) {
    case (.void, nil):
      return .return(nil, span: span)
    case (.void, .some):
      sink.diagnostic(
        code: "semantic.return.unexpected-value",
        message: "A Void function cannot return a value.",
        span: span
      )
      return nil
    case (_, nil):
      sink.diagnostic(
        code: "semantic.return.missing-value",
        message: "A non-Void function must return a value.",
        span: span
      )
      return nil
    case (_, .some(let expression)):
      guard let typedExpression = expressions.resolveExpression(
        expression,
        expected: context.returnType,
        context: &context
      ), types.requireType(typedExpression.type, equals: context.returnType, span: typedExpression.span)
      else { return nil }
      return .return(typedExpression, span: span)
    }
  }

  private func resolveBareExpression(
    _ expression: ParsedExpression,
    context: inout ExpressionContext
  ) -> TypedStatement? {
    if case .call(let callee, let arguments, let span) = expression,
      case .member(let receiver, "append", _) = callee
    {
      return resolveSequenceAppend(
        receiver: receiver, arguments: arguments, span: span, context: &context)
    }
    guard let typedExpression = expressions.resolveExpression(expression, expected: nil, context: &context) else {
      return nil
    }
    return .expression(typedExpression)
  }

  /// Resolves the one mutating collection operation in the subset. Swift permits `append` only
  /// through a mutable binding, and this first implementation deliberately requires a plain local
  /// receiver: supporting a property path would also require modelling writeback to its owner.
  private func resolveSequenceAppend(
    receiver: ParsedExpression,
    arguments: [ParsedArgument],
    span: SourceSpan,
    context: inout ExpressionContext
  ) -> TypedStatement? {
    guard case .identifier(let name, _) = receiver else {
      sink.diagnostic(
        code: "semantic.sequence-append.unsupported-receiver",
        message: "'append' is supported only on a mutable local array.",
        span: span
      )
      return nil
    }
    guard let binding = context.bindings[name] else {
      sink.diagnostic(
        code: "semantic.sequence-append.unknown-name",
        message: "Cannot append to unknown name '\(name)'.",
        span: span
      )
      return nil
    }
    guard binding.isMutable else {
      sink.diagnostic(
        code: "semantic.sequence-append.immutable",
        message: "Cannot append to immutable binding '\(name)'.",
        span: span
      )
      return nil
    }
    guard case .sequence(let elementType) = binding.type else {
      sink.diagnostic(
        code: "semantic.sequence-append.non-sequence",
        message: "'append' requires an array, but '\(name)' has type \(binding.type.displayName).",
        span: span
      )
      return nil
    }
    guard arguments.count == 1 else {
      sink.diagnostic(
        code: "semantic.sequence-append.arity",
        message: "'append' takes exactly one argument, not \(arguments.count).",
        span: span
      )
      return nil
    }
    let argument = arguments[0]
    guard argument.label == nil else {
      sink.diagnostic(
        code: "semantic.sequence-append.argument-label",
        message: "'append' takes an unlabeled argument.",
        span: argument.value.span
      )
      return nil
    }
    guard let value = expressions.resolveExpression(
      argument.value, expected: elementType, context: &context
    ), types.requireType(value.type, equals: elementType, span: value.span)
    else { return nil }
    return .sequenceAppend(name: name, value: value, span: span)
  }
}


// MARK: - Loops

extension StatementResolver {
  /// A loop's invariants and decreases measure are resolved in the loop's own scope, so they may
  /// mention the variables the loop moves. Invariants are claims, so they are checked as Bool; a
  /// decreases measure has to be an integer for Dafny to compare it across iterations.
  ///
  /// The invariants resolve in a contract context: `\result` is still out of reach, but
  /// quantifiers are exactly what an invariant about a sequence needs.
  /// Resolves one expression as a specification rather than as running code, restoring the
  /// surrounding context afterwards so the loop's body is still ordinary Swift.
  private func resolveAsSpecification(
    _ expression: ParsedExpression,
    context: inout ExpressionContext
  ) -> TypedExpression? {
    let wasInContract = context.inContract
    context.inContract = true
    defer { context.inContract = wasInContract }
    return expressions.resolveExpression(expression, expected: .boolean, context: &context)
  }

  fileprivate func resolveWhileLoop(
    condition: ParsedExpression,
    invariants: [ParsedExpression],
    decreases: ParsedExpression?,
    body: [ParsedStatement],
    span: SourceSpan,
    context: inout ExpressionContext
  ) -> TypedStatement? {
    guard let typedCondition = expressions.resolveExpression(
      condition, expected: .boolean, context: &context)
    else { return nil }

    var typedInvariants: [TypedExpression] = []
    for invariant in invariants {
      guard let typed = resolveAsSpecification(invariant, context: &context) else { return nil }
      typedInvariants.append(typed)
    }

    var typedDecreases: TypedExpression?
    if let decreases {
      guard let measure = expressions.resolveExpression(
        decreases, expected: .swiftInt, context: &context)
      else { return nil }
      typedDecreases = measure
    }

    // The body may rebind and reassign in its own scope; bindings it introduces do not escape.
    var bodyContext = context
    let typedBody = resolveStatements(body, context: &bodyContext)

    return .whileLoop(
      condition: typedCondition,
      invariants: typedInvariants,
      decreases: typedDecreases,
      body: typedBody,
      span: span
    )
  }
}


extension StatementResolver {
  /// A form the IR can carry and this stage cannot yet resolve. Reported rather than ignored, so
  /// a feature applied halfway fails loudly instead of emitting nothing.
  fileprivate func unimplemented(_ description: String, span: SourceSpan) -> TypedStatement? {
    sink.diagnostic(
      code: "semantic.statement.unimplemented",
      message: "\(description) is not supported yet.",
      span: span
    )
    return nil
  }
}


// MARK: - For loops

extension StatementResolver {
  /// A `for` loop. The measure is the range itself, so an explicit `//@ decreases` is refused
  /// rather than ignored: writing one suggests it is doing something, and it is not.
  fileprivate func resolveForLoop(
    binder: String?,
    head: ParsedLoopHead,
    invariants: [ParsedExpression],
    decreases: ParsedExpression?,
    body: [ParsedStatement],
    span: SourceSpan,
    context: inout ExpressionContext
  ) -> TypedStatement? {
    if let decreases {
      sink.diagnostic(
        code: "semantic.loop.for-with-decreases",
        message: "A 'for' loop terminates by its range, so it takes no '//@ decreases'.",
        span: decreases.span
      )
      return nil
    }
    if let binder, ReservedNames.isReserved(binder) {
      sink.diagnostic(
        code: "semantic.name.reserved", message: ReservedNames.message(for: binder), span: span)
      return nil
    }

    guard let resolved = resolveLoopHead(head, span: span, context: &context) else { return nil }

    // The binder is visible only inside the loop, and to the invariants, which are about it.
    var loopContext = context
    if let binder {
      loopContext.bindings[binder] = LocalBinding(
        type: resolved.binderType, isMutable: false, span: span)
    }

    var typedInvariants: [TypedExpression] = []
    for invariant in invariants {
      guard let typed = resolveAsSpecification(invariant, context: &loopContext) else {
        return nil
      }
      typedInvariants.append(typed)
    }

    var bodyContext = loopContext
    let typedBody = resolveStatements(body, context: &bodyContext)

    return .forLoop(
      binder: binder,
      binderType: resolved.binderType,
      head: resolved.head,
      invariants: typedInvariants,
      body: typedBody,
      span: span
    )
  }

  /// A range binds an Int; a sequence binds its element type.
  private func resolveLoopHead(
    _ head: ParsedLoopHead,
    span: SourceSpan,
    context: inout ExpressionContext
  ) -> (head: TypedLoopHead, binderType: SemanticType)? {
    switch head {
    case .range(let lower, let upper, let isClosed):
      guard let typedLower = expressions.resolveExpression(
        lower, expected: .swiftInt, context: &context),
        let typedUpper = expressions.resolveExpression(
          upper, expected: .swiftInt, context: &context)
      else { return nil }
      return (.range(lower: typedLower, upper: typedUpper, isClosed: isClosed), .swiftInt)

    case .elements(let sequence):
      guard let typedSequence = expressions.resolveExpression(
        sequence, expected: nil, context: &context)
      else { return nil }
      guard case .sequence(let element) = typedSequence.type else {
        sink.diagnostic(
          code: "semantic.loop.not-a-sequence",
          message: "A 'for' loop walks a range or a sequence, and this is neither.",
          span: sequence.span
        )
        return nil
      }
      return (.elements(typedSequence), element)
    }
  }
}
