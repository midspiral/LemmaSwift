import SwiftSyntax

extension ExpressionTranslator {
  mutating func statements(_ items: CodeBlockItemListSyntax, resultType: VerificationType,
    implicitReturn: Bool = false) throws -> [VerificationStatement] {
    var output: [VerificationStatement] = []
    for item in items {
      if let proofs {
        for annotation in proofs.source.annotations.statement(item) {
          let value = try proofs.value(annotation, translator: self)
          output.append(annotation.kind == "assert" ? .asserted(value) : .assumed(value))
        }
      }
      if let declaration = item.item.as(VariableDeclSyntax.self) {
        guard declaration.attributes.isEmpty, declaration.modifiers.isEmpty, declaration.bindings.count == 1,
          let binding = declaration.bindings.first, binding.accessorBlock == nil,
          let pattern = binding.pattern.as(IdentifierPatternSyntax.self), let initializer = binding.initializer else {
          throw TranslationError("Only initialized single local bindings are supported")
        }
        let value = try expression(initializer.value)
        let symbol = try session.symbol(at: pattern.identifier.positionAfterSkippingLeadingTrivia.utf8Offset)
        let type = try verificationType(symbol.type, generics: generics, structs: structs)
        guard value.type == type else { throw TranslationError("Compiler binding type does not match initializer") }
        variables[symbol.usr] = type
        if let refinement = refinements[symbol.usr] { output.append(.refinedBind(symbol.usr, refinement, value)) }
        else { output.append(.bind(symbol.usr, type, value)) }
      } else if let loop = item.item.as(WhileStmtSyntax.self) {
        output.append(try whileStatement(loop, resultType: resultType))
      } else if let guarded = item.item.as(GuardStmtSyntax.self) {
        guard guarded.conditions.count == 1, let condition = guarded.conditions.first?.condition.as(ExprSyntax.self) else {
          throw TranslationError("Only Boolean guard conditions are supported")
        }
        let test = try expression(condition)
        guard test.type == .bool else { throw TranslationError("Guard condition must be Bool") }
        var branch = self
        output.append(.branch(test, [], try branch.statements(guarded.body.statements, resultType: resultType)))
      } else if let statement = item.item.as(BreakStmtSyntax.self), statement.label == nil {
        output.append(.broken)
      } else if let statement = item.item.as(ContinueStmtSyntax.self), statement.label == nil {
        output.append(.continued)
      } else if let returned = item.item.as(ReturnStmtSyntax.self), let value = returned.expression {
        let expression = try expression(value)
        guard expression.type == resultType else { throw TranslationError("Return type does not match compiler signature") }
        output.append(.returned(expression))
      } else if let syntax = item.item.as(ExprSyntax.self) ?? item.item.as(ExpressionStmtSyntax.self)?.expression {
        if let branch = syntax.as(IfExprSyntax.self) {
          output.append(try conditional(branch, resultType: resultType, implicitReturn: implicitReturn && items.count == 1))
        } else if let assignment = syntax.as(InfixOperatorExprSyntax.self), assignment.operator.is(AssignmentExprSyntax.self) {
          output.append(try assignmentStatement(assignment))
        } else if implicitReturn && items.count == 1 {
          let value = try expression(syntax)
          guard value.type == resultType else { throw TranslationError("Implicit return type mismatch") }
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
    guard syntax.conditions.count == 1, let condition = syntax.conditions.first?.condition.as(ExprSyntax.self) else {
      throw TranslationError("Only Boolean while conditions are supported")
    }
    let test = try expression(condition)
    guard test.type == .bool else { throw TranslationError("While condition must be Bool") }
    let invariants = try proofs?.loop(syntax, kind: "invariant", translator: self) ?? []
    let decreases = try proofs?.loop(syntax, kind: "decreases", translator: self) ?? []
    var context = self
    return .loop(test, invariants: invariants, decreases: decreases,
      body: try context.statements(syntax.body.statements, resultType: resultType))
  }

  private func conditional(_ syntax: IfExprSyntax, resultType: VerificationType,
    implicitReturn: Bool) throws -> VerificationStatement {
    guard syntax.conditions.count == 1, let condition = syntax.conditions.first?.condition.as(ExprSyntax.self) else {
      throw TranslationError("Only Boolean if conditions are supported")
    }
    let test = try expression(condition)
    guard test.type == .bool else { throw TranslationError("Condition is not Bool") }
    var thenContext = self
    let thenBody = try thenContext.statements(syntax.body.statements, resultType: resultType, implicitReturn: implicitReturn)
    var elseContext = self
    let elseBody: [VerificationStatement]
    if let branch = syntax.elseBody?.as(IfExprSyntax.self) {
      elseBody = [try elseContext.conditional(branch, resultType: resultType, implicitReturn: implicitReturn)]
    } else if let body = syntax.elseBody?.as(CodeBlockSyntax.self) {
      elseBody = try elseContext.statements(body.statements, resultType: resultType, implicitReturn: implicitReturn)
    } else { elseBody = [] }
    return .branch(test, thenBody, elseBody)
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
      let value = try expression(assignment.rightOperand)
      guard case .sequence(let element) = type, index.type == .int, value.type == element else {
        throw TranslationError("Unsupported subscript assignment")
      }
      return .update(id, index, value)
    }
    let (id, type) = try local(assignment.leftOperand)
    let value = try expression(assignment.rightOperand)
    guard value.type == type else { throw TranslationError("Assignment type mismatch") }
    return .assign(id, value)
  }

  private func mutationStatement(_ call: FunctionCallExprSyntax) throws -> VerificationStatement {
    guard let member = call.calledExpression.as(MemberAccessExprSyntax.self), let base = member.base,
      call.arguments.count == 1, let argument = call.arguments.first, call.trailingClosure == nil,
      call.additionalTrailingClosures.isEmpty else { throw TranslationError("Unsupported collection mutation") }
    let (id, type) = try local(base)
    let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
    let value = try expression(argument.expression)
    guard case .sequence(let element) = type, binding.usr.hasPrefix("s:Sa") else {
      throw TranslationError("Mutation is not a modeled Swift.Array operation")
    }
    if member.declName.baseName.identifier?.name == "append", argument.label == nil, value.type == element {
      return .append(id, value)
    }
    guard member.declName.baseName.identifier?.name == "remove", argument.label?.identifier?.name == "at", value.type == .int else {
      throw TranslationError("Unsupported Swift.Array mutation")
    }
    return .remove(id, value)
  }
}
