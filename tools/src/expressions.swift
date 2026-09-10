import SwiftSyntax

struct ExpressionTranslator {
  let session: CompilerSession
  let generics: Set<String>
  let functions: Set<String>
  var variables: [String: VerificationType]
  var aliases: [String: String] = [:]
  var inSpecification = false

  func compilerType(_ expression: ExprSyntax) throws -> VerificationType {
    let start = expression.positionAfterSkippingLeadingTrivia.utf8Offset
    let length = expression.endPositionBeforeTrailingTrivia.utf8Offset - start
    guard let spelling = session.type(at: start, length: length) else {
      throw TranslationError("Missing compiler type at byte \(start): \(expression.trimmedDescription)")
    }
    return try verificationType(spelling, generics: generics)
  }

  func expression(_ syntax: ExprSyntax) throws -> VerificationExpression {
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
      guard !inSpecification, call.trailingClosure == nil, call.additionalTrailingClosures.isEmpty,
        let callee = call.calledExpression.as(DeclReferenceExprSyntax.self) else {
        throw TranslationError("Only compiler-bound free-function calls in Swift bodies are supported")
      }
      let binding = try session.symbol(at: callee.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
      guard functions.contains(binding.usr) else {
        throw TranslationError("Call target must be a selected verified function: \(callee.baseName.text)")
      }
      return .call(binding.usr, try call.arguments.map { try expression($0.expression) }, type)
    }
    if let member = syntax.as(MemberAccessExprSyntax.self), let base = member.base,
      member.declName.baseName.text == "count" {
      let value = try expression(base)
      guard case .sequence = value.type, type == .int else { throw TranslationError("Only Array.count is supported") }
      let binding = try session.symbol(at: member.declName.baseName.positionAfterSkippingLeadingTrivia.utf8Offset)
      guard binding.usr.hasPrefix("s:Sa") else { throw TranslationError("count is not Swift.Array.count") }
      return .count(value)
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

  private func binaryExpression(_ syntax: InfixOperatorExprSyntax, type: VerificationType) throws -> VerificationExpression {
    guard let op = syntax.operator.as(BinaryOperatorExprSyntax.self) else {
      throw TranslationError("Unsupported operator expression")
    }
    let lhs = try expression(syntax.leftOperand)
    let rhs = try expression(syntax.rightOperand)
    let spelling = op.operator.text
    let accepted: Bool
    switch spelling {
    case "+", "-", "*": accepted = lhs.type == .int && rhs.type == .int && type == .int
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
