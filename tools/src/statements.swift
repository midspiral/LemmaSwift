import SwiftSyntax

extension ExpressionTranslator {
  mutating func statements(_ items: CodeBlockItemListSyntax, resultType: VerificationType,
    implicitReturn: Bool = false) throws -> [VerificationStatement] {
    var output: [VerificationStatement] = []
    for item in items {
      if let declaration = item.item.as(VariableDeclSyntax.self) {
        guard declaration.attributes.isEmpty, declaration.modifiers.isEmpty, declaration.bindings.count == 1,
          let binding = declaration.bindings.first, binding.accessorBlock == nil,
          let pattern = binding.pattern.as(IdentifierPatternSyntax.self), let initializer = binding.initializer else {
          throw TranslationError("Only initialized single local bindings are supported")
        }
        guard try swiftIdentifier(pattern.identifier) != "result" else {
          throw TranslationError("'result' is reserved for postconditions")
        }
        let value = try expression(initializer.value)
        let symbol = try session.symbol(at: pattern.identifier.positionAfterSkippingLeadingTrivia.utf8Offset)
        let type = try verificationType(symbol.type, generics: generics)
        guard value.type == type else { throw TranslationError("Compiler binding type does not match initializer") }
        variables[symbol.usr] = type
        output.append(.bind(symbol.usr, type, value))
      } else if let returned = item.item.as(ReturnStmtSyntax.self), let value = returned.expression {
        let expression = try expression(value)
        guard expression.type == resultType else { throw TranslationError("Return type does not match compiler signature") }
        output.append(.returned(expression))
      } else if let syntax = item.item.as(ExprSyntax.self) ?? item.item.as(ExpressionStmtSyntax.self)?.expression {
        if let branch = syntax.as(IfExprSyntax.self) {
          output.append(try conditional(branch, resultType: resultType, implicitReturn: implicitReturn && items.count == 1))
        } else if let assignment = syntax.as(InfixOperatorExprSyntax.self), assignment.operator.is(AssignmentExprSyntax.self) {
          output.append(try assignmentStatement(assignment))
        } else if let call = syntax.as(FunctionCallExprSyntax.self), call.calledExpression.is(MemberAccessExprSyntax.self) {
          output.append(try mutationStatement(call))
        } else if implicitReturn && items.count == 1 {
          let value = try expression(syntax)
          guard value.type == resultType else { throw TranslationError("Implicit return type mismatch") }
          output.append(.returned(value))
        } else {
          throw TranslationError("Unsupported expression statement: \(syntax.trimmedDescription)")
        }
      } else {
        throw TranslationError("Unsupported statement: \(item.trimmedDescription)")
      }
    }
    return output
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
      member.declName.baseName.text == "remove", call.arguments.count == 1,
      let argument = call.arguments.first, argument.label?.text == "at", call.trailingClosure == nil,
      call.additionalTrailingClosures.isEmpty else { throw TranslationError("Only Array.remove(at:) mutation is supported") }
    let (id, type) = try local(base)
    let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
    let index = try expression(argument.expression)
    guard case .sequence = type, index.type == .int, binding.usr.hasPrefix("s:Sa") else {
      throw TranslationError("Mutation is not Swift.Array.remove(at:)")
    }
    return .remove(id, index)
  }
}
