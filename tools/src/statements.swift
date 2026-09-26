import SwiftSyntax

extension ExpressionTranslator {
  mutating func statements(_ items: some Collection<CodeBlockItemSyntax>, resultType: VerificationType,
    implicitReturn: Bool = false) throws -> [VerificationStatement] {
    var output: [VerificationStatement] = []
    for (index, item) in items.enumerated() {
      if let proofs {
        for annotation in proofs.source.annotations.statement(item) {
          let value = try proofs.value(annotation, translator: self)
          output.append(annotation.kind == "assert" ? .asserted(value) : .assumed(value))
        }
      }
      if let declaration = item.item.as(VariableDeclSyntax.self) {
        guard declaration.attributes.isEmpty, declaration.modifiers.isEmpty, declaration.bindings.count == 1,
          let binding = declaration.bindings.first, binding.accessorBlock == nil,
          let pattern = binding.pattern.as(IdentifierPatternSyntax.self) else {
          throw TranslationError("Only initialized single local bindings are supported")
        }
        let symbol = try session.symbol(at: pattern.identifier.positionAfterSkippingLeadingTrivia.utf8Offset)
        let type = try verificationType(symbol.type, generics: generics, nominals: nominals)
        let value: VerificationExpression
        if let initializer = binding.initializer { value = try expression(initializer.value, expected: type) }
        else if declaration.bindingSpecifier.tokenKind == .keyword(.var), case .optional = type {
          value = .builtin("optional.none", [], type)
        } else { throw TranslationError("Only initialized locals or default-nil optional variables are supported") }
        variables[symbol.usr] = type
        if binding.typeAnnotation?.type.is(ImplicitlyUnwrappedOptionalTypeSyntax.self) == true {
          implicitUnwraps.insert(symbol.usr)
        }
        if let refinement = refinements[symbol.usr] { output.append(.refinedBind(symbol.usr, refinement, value)) }
        else { output.append(.bind(symbol.usr, type, value)) }
      } else if let loop = item.item.as(WhileStmtSyntax.self) {
        output.append(try whileStatement(loop, resultType: resultType))
      } else if let guarded = item.item.as(GuardStmtSyntax.self) {
        var branch = self
        let failure = try branch.statements(guarded.body.statements, resultType: resultType)
        // Put the continuation in the successful branch so optional bindings
        // keep their scope. Swift has already checked that the else arm exits.
        output += try conditions(Array(guarded.conditions), failure: failure) { context in
          var continuation = context
          return try continuation.statements(items.dropFirst(index + 1), resultType: resultType)
        }
        return output
      } else if let statement = item.item.as(BreakStmtSyntax.self), statement.label == nil {
        guard !breakTargetsSwitch else { throw TranslationError("break from a switch is unsupported") }
        output.append(.broken)
      } else if let statement = item.item.as(ContinueStmtSyntax.self), statement.label == nil {
        output.append(.continued)
      } else if let returned = item.item.as(ReturnStmtSyntax.self), let value = returned.expression {
        let expression = try expression(value, expected: resultType)
        output.append(.returned(expression))
      } else if let syntax = item.item.as(ExprSyntax.self) ?? item.item.as(ExpressionStmtSyntax.self)?.expression {
        if let branch = syntax.as(IfExprSyntax.self) {
          output += try conditional(branch, resultType: resultType, implicitReturn: implicitReturn && items.count == 1)
        } else if let match = syntax.as(SwitchExprSyntax.self) {
          output.append(try switchStatement(match, resultType: resultType, implicitReturn: implicitReturn && items.count == 1))
        } else if let assignment = syntax.as(InfixOperatorExprSyntax.self), assignment.operator.is(AssignmentExprSyntax.self) {
          output.append(try assignmentStatement(assignment))
        } else if implicitReturn && items.count == 1 {
          let value = try expression(syntax, expected: resultType)
          output.append(.returned(value))
        } else if let call = syntax.as(FunctionCallExprSyntax.self), call.calledExpression.is(MemberAccessExprSyntax.self) {
          output.append(try mutationStatement(call))
        } else {
          throw TranslationError("Unsupported expression statement: \(syntax.trimmedDescription)")
        }
      } else {
        throw TranslationError("Unsupported statement: \(item.trimmedDescription)")
      }
    }
    return output
  }

  private func whileStatement(_ syntax: WhileStmtSyntax, resultType: VerificationType) throws -> VerificationStatement {
    let invariants = try proofs?.loop(syntax, kind: "invariant", translator: self) ?? []
    let decreases = try proofs?.loop(syntax, kind: "decreases", translator: self) ?? []
    var context = self
    context.breakTargetsSwitch = false
    if syntax.conditions.count == 1, let condition = syntax.conditions.first?.condition.as(ExprSyntax.self) {
      return .loop(try expression(condition, expected: .bool), invariants: invariants, decreases: decreases,
        body: try context.statements(syntax.body.statements, resultType: resultType))
    }
    // The condition executes at the top of every iteration, including after
    // continue. Binding failure exits this loop; bindings stay inside its body.
    let body = try context.conditions(Array(syntax.conditions), failure: [.broken]) { branch in
      var branch = branch
      return try branch.statements(syntax.body.statements, resultType: resultType)
    }
    return .loop(.boolean(true), invariants: invariants, decreases: decreases, body: body)
  }

  private func switchStatement(_ syntax: SwitchExprSyntax, resultType: VerificationType,
    implicitReturn: Bool) throws -> VerificationStatement {
    let match = try switchMatch(syntax) { branch, arm in
      try branch.statements(arm.statements, resultType: resultType, implicitReturn: implicitReturn)
    }
    if case .optional = match.input.type,
      let present = match.cases.first(where: { $0.constructorID == "optional.some" }),
      let absent = match.cases.first(where: { $0.constructorID == "optional.none" }) {
      return .optionalMatch(VerificationOptionalMatch(input: match.input, binding: present.bindings[0],
        present: present.body, absent: absent.body))
    }
    return .matched(match)
  }

  func specificationSwitchExpression(_ syntax: SwitchExprSyntax,
    resultType: VerificationType) throws -> VerificationExpression {
    let match = try switchMatch(syntax) { branch, arm in
      guard arm.statements.count == 1, let item = arm.statements.first,
        let value = item.item.as(ExprSyntax.self) ?? item.item.as(ExpressionStmtSyntax.self)?.expression else {
        throw TranslationError("A specification switch arm must contain exactly one expression")
      }
      return try branch.expression(value, expected: resultType)
    }
    if case .optional = match.input.type,
      let present = match.cases.first(where: { $0.constructorID == "optional.some" }),
      let absent = match.cases.first(where: { $0.constructorID == "optional.none" }) {
      return .optionalMatch(VerificationOptionalMatch(input: match.input, binding: present.bindings[0],
        present: present.body, absent: absent.body))
    }
    return .matched(match, resultType)
  }

  private func switchMatch<Body>(_ syntax: SwitchExprSyntax,
    translate: (inout ExpressionTranslator, SwitchCaseSyntax) throws -> Body) throws -> VerificationMatch<Body> {
    let subject = try expression(syntax.subject)
    let constructors = try switchConstructors(for: subject.type)
    var covered = Set<String>()
    var cases: [VerificationMatchCase<Body>] = []
    var sawDefault = false
    for item in syntax.cases {
      guard let arm = item.as(SwitchCaseSyntax.self), arm.attribute == nil, !sawDefault else {
        throw TranslationError("Conditional/attributed switch cases and cases after default are unsupported")
      }
      var branch = self
      branch.breakTargetsSwitch = true
      if arm.label.is(SwitchDefaultLabelSyntax.self) {
        sawDefault = true
        let body = try translate(&branch, arm)
        for constructor in constructors where !covered.contains(constructor.id) {
          cases.append(VerificationMatchCase(constructorID: constructor.id,
            bindings: constructor.fields.map { _ in nil }, body: body))
          covered.insert(constructor.id)
        }
        continue
      }
      let pattern = try switchPattern(arm, type: subject.type, constructors: constructors)
      guard covered.insert(pattern.constructor.id).inserted else {
        throw TranslationError("Repeated enum cases are unsupported")
      }
      let bindings = try branch.switchBindings(pattern.payloads, fields: pattern.constructor.fields)
      cases.append(VerificationMatchCase(constructorID: pattern.constructor.id, bindings: bindings,
        body: try translate(&branch, arm)))
    }
    guard covered == Set(constructors.map(\.id)) else {
      throw TranslationError("Enum switch must cover every case or provide a default")
    }
    return VerificationMatch(input: subject, cases: cases)
  }

  private func switchConstructors(for type: VerificationType) throws -> [VerificationConstructor] {
    if case .optional(let wrapped) = type {
      return [VerificationConstructor(id: "optional.none", name: "None", fields: []),
        VerificationConstructor(id: "optional.some", name: "Some", fields: [VerificationParameter(id: "optional.value", type: wrapped)])]
    }
    if case .nominal(let typeID) = type, nominals.catalog.types[typeID]?.kind == .enumeration {
      return try nominals.model(typeID).constructors
    }
    throw TranslationError("Only switches over modeled enums are supported")
  }

  private func switchPattern(_ arm: SwitchCaseSyntax, type: VerificationType,
    constructors: [VerificationConstructor]) throws -> (constructor: VerificationConstructor, payloads: [ExprSyntax]) {
    guard let label = arm.label.as(SwitchCaseLabelSyntax.self), label.caseItems.count == 1,
      let item = label.caseItems.first, item.whereClause == nil else {
      throw TranslationError("Enum switches require one case pattern per arm, without where clauses")
    }
    let pattern = item.pattern.as(ValueBindingPatternSyntax.self)?.pattern ?? item.pattern
    guard let expression = pattern.as(ExpressionPatternSyntax.self)?.expression else {
      throw TranslationError("Only enum case patterns are supported; use default for a catch-all")
    }
    let call = expression.as(FunctionCallExprSyntax.self)
    let optionalPattern = expression.as(OptionalChainingExprSyntax.self)
    let member = (call?.calledExpression ?? expression).as(MemberAccessExprSyntax.self)
    let constructor: VerificationConstructor?
    if case .optional = type {
      // Normalize `value?` / `.some(value)` and `nil` / `.none` by identity,
      // independent of the order of the optional constructors.
      let caseID: String?
      if optionalPattern != nil { caseID = "optional.some" }
      else if expression.is(NilLiteralExprSyntax.self) { caseID = "optional.none" }
      else if let member {
        caseID = try optionalCase(session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset))
      } else { caseID = nil }
      constructor = constructors.first { $0.id == caseID }
    } else if case .nominal(let typeID) = type, let member {
      constructor = try nominals.enumCase(at: member, typeID: typeID, session: session)
    } else { constructor = nil }
    guard let constructor else { throw TranslationError("Switch pattern is not a compiler-bound enum case") }
    let payloads: [ExprSyntax]
    if let call {
      guard call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty,
        call.arguments.count == constructor.fields.count else {
        throw TranslationError("Enum patterns must match each associated value separately")
      }
      payloads = call.arguments.map(\.expression)
    } else if let optionalPattern { payloads = [optionalPattern.expression] }
    else { payloads = [] }
    return (constructor, payloads)
  }

  private mutating func switchBindings(_ payloads: [ExprSyntax],
    fields: [VerificationParameter]) throws -> [VerificationParameter?] {
    // A bare case name matches its constructor without binding any payloads.
    guard !payloads.isEmpty else { return fields.map { _ in nil } }
    return try zip(payloads, fields).map { expression, field in
      if expression.is(DiscardAssignmentExprSyntax.self) { return nil }
      guard let payload = expression.as(PatternExprSyntax.self)?.pattern else {
        throw TranslationError("Enum payload patterns support only bindings and wildcards")
      }
      let unwrapped = payload.as(ValueBindingPatternSyntax.self)?.pattern ?? payload
      if unwrapped.is(WildcardPatternSyntax.self) { return nil }
      guard let identifier = unwrapped.as(IdentifierPatternSyntax.self) else {
        throw TranslationError("Nested enum payload patterns are unsupported")
      }
      let binding = try session.symbol(at: identifier.identifier.positionAfterSkippingLeadingTrivia.utf8Offset)
      guard binding.kind.hasSuffix(".var.local"),
        try verificationType(binding.type, generics: generics, nominals: nominals) == field.type else {
        throw TranslationError("Enum payload binding differs from its compiler-bound slot")
      }
      variables[binding.usr] = field.type
      return VerificationParameter(id: binding.usr, type: refinements[binding.usr] ?? field.type)
    }
  }

  private func conditional(_ syntax: IfExprSyntax, resultType: VerificationType,
    implicitReturn: Bool) throws -> [VerificationStatement] {
    var elseContext = self
    let elseBody: [VerificationStatement]
    if let branch = syntax.elseBody?.as(IfExprSyntax.self) {
      elseBody = try elseContext.conditional(branch, resultType: resultType, implicitReturn: implicitReturn)
    } else if let body = syntax.elseBody?.as(CodeBlockSyntax.self) {
      elseBody = try elseContext.statements(body.statements, resultType: resultType, implicitReturn: implicitReturn)
    } else { elseBody = [] }
    return try conditions(Array(syntax.conditions), failure: elseBody) { context in
      var branch = context
      return try branch.statements(syntax.body.statements, resultType: resultType, implicitReturn: implicitReturn)
    }
  }

  private func conditions(_ remaining: [ConditionElementSyntax], failure: [VerificationStatement],
    success: (ExpressionTranslator) throws -> [VerificationStatement]) throws -> [VerificationStatement] {
    guard let first = remaining.first else { return try success(self) }
    let rest = Array(remaining.dropFirst())
    if let syntax = first.condition.as(ExprSyntax.self) {
      let test = try expression(syntax, expected: .bool)
      guard test.type == .bool else { throw TranslationError("Condition is not Bool") }
      return [.branch(test, try conditions(rest, failure: failure, success: success), failure)]
    }
    guard let optional = first.condition.as(OptionalBindingConditionSyntax.self) else {
      throw TranslationError("Conditions support Boolean expressions and single optional bindings")
    }
    return try optionalCondition(optional, failure: failure) { branch in
      try branch.conditions(rest, failure: failure, success: success)
    }
  }

  private func optionalCondition(_ syntax: OptionalBindingConditionSyntax, failure: [VerificationStatement],
    success: (ExpressionTranslator) throws -> [VerificationStatement]) throws -> [VerificationStatement] {
    guard let pattern = syntax.pattern.as(IdentifierPatternSyntax.self) else {
      throw TranslationError("Conditions support Boolean expressions and single optional bindings")
    }
    let binding = try session.symbol(at: pattern.identifier.positionAfterSkippingLeadingTrivia.utf8Offset)
    let type = try verificationType(binding.type, generics: generics, nominals: nominals)
    let value = try optionalInput(syntax, binding: binding)
    guard value.type == .optional(type) else { throw TranslationError("Optional binding differs from its compiler payload type") }

    // Only the successful branch can see the unwrapped binding.
    var branch = self
    branch.variables[binding.usr] = type
    let payload = VerificationParameter(id: binding.usr, type: refinements[binding.usr] ?? type)
    return [.optionalMatch(VerificationOptionalMatch(input: value, binding: payload,
      present: try success(branch), absent: failure))]
  }

  private func optionalInput(_ syntax: OptionalBindingConditionSyntax,
    binding: CompilerSymbol) throws -> VerificationExpression {
    if let initializer = syntax.initializer { return try expression(initializer.value) }
    // Shorthand `if let x` has two identities at the same token. SourceKit's
    // secondary symbol identifies the original optional, not a name search.
    let originals = binding.secondarySymbols.filter { variables[$0.usr] != nil }
    guard originals.count == 1, let original = originals.first, let type = variables[original.usr] else {
      throw TranslationError("Missing compiler binding for shorthand optional input")
    }
    return .variable(aliases[original.usr] ?? original.usr, type)
  }

  private func local(_ syntax: ExprSyntax) throws -> (String, VerificationType) {
    guard let reference = syntax.as(DeclReferenceExprSyntax.self) else {
      throw TranslationError("Mutation requires a local variable")
    }
    let symbol = try session.symbol(at: reference.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
    guard let type = variables[symbol.usr] else { throw TranslationError("Mutation target lacks a local compiler binding") }
    return (symbol.usr, type)
  }

  private func assignmentStatement(_ assignment: InfixOperatorExprSyntax) throws -> VerificationStatement {
    if let subscriptCall = assignment.leftOperand.as(SubscriptCallExprSyntax.self),
      subscriptCall.arguments.count == 1, let argument = subscriptCall.arguments.first, argument.label == nil {
      let (id, type) = try local(subscriptCall.calledExpression)
      let index = try expression(argument.expression)
      guard case .sequence(let element) = type, index.type == .int else {
        throw TranslationError("Unsupported subscript assignment")
      }
      let value = try expression(assignment.rightOperand, expected: element)
      return .update(id, index, value)
    }
    let (id, type) = try local(assignment.leftOperand)
    let value = try expression(assignment.rightOperand, expected: type)
    return .assign(id, value)
  }

  private func mutationStatement(_ call: FunctionCallExprSyntax) throws -> VerificationStatement {
    guard let member = call.calledExpression.as(MemberAccessExprSyntax.self), let base = member.base,
      call.arguments.count == 1, let argument = call.arguments.first, call.trailingClosure == nil,
      call.additionalTrailingClosures.isEmpty else { throw TranslationError("Unsupported collection mutation") }
    let (id, type) = try local(base)
    let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
    guard case .sequence(let element) = type, binding.usr.hasPrefix("s:Sa") else {
      throw TranslationError("Mutation is not a modeled Swift.Array operation")
    }
    if member.declName.baseName.identifier?.name == "append", argument.label == nil {
      return .append(id, try expression(argument.expression, expected: element))
    }
    let value = try expression(argument.expression)
    guard member.declName.baseName.identifier?.name == "remove", argument.label?.identifier?.name == "at", value.type == .int else {
      throw TranslationError("Unsupported Swift.Array mutation")
    }
    return .remove(id, value)
  }
}
