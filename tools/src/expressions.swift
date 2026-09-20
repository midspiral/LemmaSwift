import SwiftSyntax

struct ExpressionTranslator {
  let session: CompilerSession
  let generics: Set<String>
  let functions: Set<String>
  var variables: [String: VerificationType]
  let nominals: NominalModels
  var aliases: [String: String] = [:]
  var inSpecification = false
  var proofs: ProofContext?
  var pureFunctions: Set<String> = []
  var quantifiers: [String: GeneratedQuantifier] = [:]
  var refinements: [String: VerificationType] = [:]
  var breakTargetsSwitch = false

  func compilerType(_ expression: ExprSyntax) throws -> VerificationType {
    let start = expression.positionAfterSkippingLeadingTrivia.utf8Offset
    let length = expression.endPositionBeforeTrailingTrivia.utf8Offset - start
    guard let spelling = session.type(at: start, length: length) else {
      throw TranslationError("Missing compiler type at byte \(start): \(expression.trimmedDescription)")
    }
    return try verificationType(spelling, generics: generics, nominals: nominals)
  }

  func expression(_ syntax: ExprSyntax) throws -> VerificationExpression {
    if let construction = try enumConstruction(syntax) { return construction }
    let type = try compilerType(syntax)
    if let value = syntax.as(IntegerLiteralExprSyntax.self) {
      let text = value.literal.text.replacingOccurrences(of: "_", with: "")
      guard type == .int, text.allSatisfy({ $0.isASCII && $0.isNumber }) else {
        throw TranslationError("Only decimal Int literals are supported")
      }
      return .integer(text)
    }
    if let value = syntax.as(BooleanLiteralExprSyntax.self) { return .boolean(value.literal.text == "true") }
    if let name = syntax.as(DeclReferenceExprSyntax.self) {
      let binding = try session.symbol(at: name.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
      guard variables[binding.usr] == type else {
        throw TranslationError("Reference is not a compiler-bound local or parameter: \(name.trimmedDescription)")
      }
      return .variable(aliases[binding.usr] ?? binding.usr, type)
    }
    if let tuple = syntax.as(TupleExprSyntax.self), tuple.elements.count == 1,
      let element = tuple.elements.first, element.label == nil {
      return try expression(element.expression)
    }
    if let binary = syntax.as(InfixOperatorExprSyntax.self) { return try binaryExpression(binary, type: type) }
    if let conditional = syntax.as(TernaryExprSyntax.self) {
      let condition = try expression(conditional.condition)
      let yes = try expression(conditional.thenExpression)
      let no = try expression(conditional.elseExpression)
      guard condition.type == .bool, yes.type == type, no.type == type else {
        throw TranslationError("Invalid conditional expression types")
      }
      return .conditional(condition, yes, no, type)
    }
    if let prefix = syntax.as(PrefixOperatorExprSyntax.self) {
      // Swift reports a signed literal as one typed constant; its unsigned
      // SwiftSyntax child need not have an independent compiler type fact.
      if prefix.operator.text == "-", type == .int,
        let literal = prefix.expression.as(IntegerLiteralExprSyntax.self) {
        let text = literal.literal.text.replacingOccurrences(of: "_", with: "")
        guard text.allSatisfy({ $0.isASCII && $0.isNumber }) else {
          throw TranslationError("Only decimal Int literals are supported")
        }
        return .unary("-", .integer(text), .int)
      }
      let operand = try expression(prefix.expression)
      guard (prefix.operator.text == "!" && operand.type == .bool && type == .bool)
        || (prefix.operator.text == "-" && operand.type == .int && type == .int) else {
        throw TranslationError("Unsupported prefix operator")
      }
      try requireSwiftOperator(prefix.operator)
      return .unary(prefix.operator.text, operand, type)
    }
    if let call = syntax.as(FunctionCallExprSyntax.self) {
      if case .nominal(let typeID) = type, let construction = try recordConstruction(call, typeID: typeID) {
        return construction
      }
      guard call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty,
        let callee = call.calledExpression.as(DeclReferenceExprSyntax.self) else {
        throw TranslationError("Only compiler-bound free-function calls in Swift bodies are supported")
      }
      let binding = try session.symbol(at: callee.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
      if let quantifier = quantifiers[binding.usr], inSpecification {
        return try quantifiedExpression(call, kind: quantifier.kind, domain: quantifier.domain)
      }
      guard functions.contains(binding.usr) else {
        throw TranslationError("Call target must be a selected verified function: \(callee.baseName.text)")
      }
      guard !inSpecification || pureFunctions.contains(binding.usr) else {
        throw TranslationError("Only verified pure functions are callable in specifications")
      }
      return .call(binding.usr, try call.arguments.map { try expression($0.expression) }, type)
    }
    if let member = syntax.as(MemberAccessExprSyntax.self), let base = member.base {
      let value = try expression(base)
      if case .nominal(let typeID) = value.type {
        let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
        let model = try nominals.model(typeID)
        guard nominals.catalog.types[typeID]?.kind == .structure,
          let field = model.constructors[0].fields.first(where: { $0.id == binding.usr }), field.type == type else {
          throw TranslationError("Record access requires a compiler-bound stored field; computed properties are unsupported")
        }
        return .project(value, field.id, field.type)
      }
      if member.declName.baseName.text == "count" {
        guard case .sequence = value.type, type == .int else { throw TranslationError("Only Array.count is supported") }
        let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
        guard binding.usr.hasPrefix("s:Sa") else { throw TranslationError("count is not Swift.Array.count") }
        return .count(value)
      }
    }
    if let subscriptCall = syntax.as(SubscriptCallExprSyntax.self), subscriptCall.arguments.count == 1,
      let argument = subscriptCall.arguments.first, argument.label == nil,
      subscriptCall.trailingClosure == nil, subscriptCall.additionalTrailingClosures.isEmpty {
      let base = try expression(subscriptCall.calledExpression)
      let index = try expression(argument.expression)
      guard case .sequence(let element) = base.type, element == type, index.type == .int else {
        throw TranslationError("Only integer Array subscripts are supported")
      }
      return .index(base, index, type)
    }
    if let array = syntax.as(ArrayExprSyntax.self), case .sequence(let element) = type {
      let values = try array.elements.map { try expression($0.expression) }
      guard values.allSatisfy({ $0.type == element }) else { throw TranslationError("Array element type mismatch") }
      return .array(values, type)
    }
    throw TranslationError("Unsupported expression: \(syntax.trimmedDescription)")
  }

  private func enumConstruction(_ syntax: ExprSyntax) throws -> VerificationExpression? {
    let call = syntax.as(FunctionCallExprSyntax.self)
    guard let member = (call?.calledExpression ?? syntax).as(MemberAccessExprSyntax.self) else { return nil }
    let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
    guard binding.kind.hasSuffix(".enumelement") else { return nil }
    // A case's declaration identity fixes its result type. SourceKit can spell
    // contextual array elements as Array<E>.ArrayLiteralElement, so do not
    // guess/expand aliases from the expression's display spelling instead.
    guard let typeID = nominals.catalog.owners[binding.usr],
      let constructor = try nominals.enumCase(at: member, typeID: typeID, session: session) else {
      throw TranslationError("Enum construction requires a local compiler-bound case")
    }
    if let call {
      guard call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty else {
        throw TranslationError("Enum construction does not accept trailing closures")
      }
    } else if !constructor.fields.isEmpty {
      throw TranslationError("Enum construction requires associated values")
    }
    let arguments = try (call?.arguments ?? []).map { try expression($0.expression) }
    guard arguments.map(\.type) == constructor.fields.map(\.type) else {
      throw TranslationError("Enum arguments do not match compiler-bound payloads")
    }
    return .construct(constructor.id, arguments, .nominal(typeID))
  }

  private func recordConstruction(_ call: FunctionCallExprSyntax, typeID: String) throws -> VerificationExpression? {
    let token = call.calledExpression.as(DeclReferenceExprSyntax.self)?.baseName
      ?? call.calledExpression.as(MemberAccessExprSyntax.self)?.declName.baseName
    guard let token else { return nil }
    let offset = token.positionAfterSkippingLeadingTrivia.utf8Offset
    let binding = try session.symbol(at: offset)
    guard ([binding] + binding.secondarySymbols).contains(where: { $0.kind.hasSuffix(".function.constructor") }) else {
      return nil // A verified free function returning a record is still a call.
    }
    guard call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty else {
      throw TranslationError("Structural construction does not accept trailing closures")
    }
    let construction = try nominals.catalog.construction(at: offset, session: session,
      argumentCount: call.arguments.count, resultTypeID: typeID)
    let constructor = try nominals.model(typeID).constructors[0]
    let arguments = try call.arguments.map { try expression($0.expression) }
    let order = try constructor.fields.map { field in
      guard let index = construction.argumentFieldIDs.firstIndex(of: field.id), arguments[index].type == field.type else {
        throw TranslationError("Constructor arguments do not match compiler-bound stored fields")
      }
      return index
    }
    return .construct(constructor.id, arguments, .nominal(typeID), fieldOrder: order)
  }

  private func binaryExpression(_ syntax: InfixOperatorExprSyntax, type: VerificationType) throws -> VerificationExpression {
    guard let op = syntax.operator.as(BinaryOperatorExprSyntax.self) else {
      throw TranslationError("Unsupported operator expression")
    }
    let lhs = try expression(syntax.leftOperand)
    let rhs = try expression(syntax.rightOperand)
    let spelling = op.operator.text
    let accepted: Bool
    switch spelling {
    case "+", "-", "*", "/", "%": accepted = lhs.type == .int && rhs.type == .int && type == .int
    case "<", "<=", ">", ">=": accepted = lhs.type == .int && rhs.type == .int && type == .bool
    case "==", "!=": accepted = lhs.type == rhs.type && supportsEquality(lhs.type) && type == .bool
    case "&&", "||": accepted = lhs.type == .bool && rhs.type == .bool && type == .bool
    default: accepted = false
    }
    guard accepted else { throw TranslationError("No verification model for operator '\(spelling)'") }
    try requireSwiftOperator(op.operator)
    return .binary(spelling, lhs, rhs, type)
  }

  private func requireSwiftOperator(_ token: TokenSyntax) throws {
    let binding = try session.symbol(at: token.positionAfterSkippingLeadingTrivia.utf8Offset)
    guard binding.usr.hasPrefix("s:S") || binding.usr.hasPrefix("s:s") else {
      throw TranslationError("Operator is not a supported Swift standard-library operation")
    }
  }
}

extension ExpressionTranslator {
  func quantifiedExpression(_ call: FunctionCallExprSyntax, kind: QuantifierKind,
    domain: VerificationType) throws -> VerificationExpression {
    guard call.arguments.count == 1,
      let closure = call.arguments.first?.expression.as(ClosureExprSyntax.self),
      let parameters = closure.signature?.parameterClause?.as(ClosureParameterClauseSyntax.self),
      parameters.parameters.count == 1, let parameter = parameters.parameters.first,
      closure.statements.count == 1,
      let returned = closure.statements.first?.item.as(ReturnStmtSyntax.self),
      let expression = returned.expression else {
      throw TranslationError("Malformed compiler-bound quantifier helper")
    }
    let identifier = parameter.secondName ?? parameter.firstName
    let symbol = try session.symbol(at: identifier.positionAfterSkippingLeadingTrivia.utf8Offset)
    var scope = self
    scope.variables[symbol.usr] = .int
    let body = try scope.expression(expression)
    guard body.type == .bool else { throw TranslationError("Quantifier body must be Bool") }
    return .quantified(kind, [VerificationParameter(id: symbol.usr, type: domain)], body)
  }
}
