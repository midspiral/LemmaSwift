// The expression forms the verification subset lowers. Structure comes from the operator-folded
// syntax tree, so there is no precedence table here: an infix node's grouping is Swift's. What
// this file decides is meaning — which nodes the subset can express, and the exact tree they
// become. Operator support is deliberately not decided here: any folded infix operator lowers to
// a `.binary` the resolver then accepts or refuses, so an unsupported operator gets a semantic
// diagnostic naming it rather than a parse failure.

import LemmaSwiftCompiler
import SwiftSyntax

extension BodyLowerer {
  func lowerExpression(_ expression: ExprSyntax) throws -> ParsedExpression {
    if let literal = expression.as(BooleanLiteralExprSyntax.self) {
      return .boolean(literal.literal.text == "true", span(of: literal))
    }
    if let literal = expression.as(IntegerLiteralExprSyntax.self) {
      return try integer(from: literal)
    }
    if let literal = expression.as(NilLiteralExprSyntax.self) {
      return .nilLiteral(span(of: literal))
    }
    if let literal = expression.as(StringLiteralExprSyntax.self) {
      return try string(from: literal)
    }
    if let reference = expression.as(DeclReferenceExprSyntax.self) {
      guard reference.argumentNames == nil else {
        throw unsupportedExpression(reference.baseName.text, at: span(of: reference))
      }
      return .identifier(reference.baseName.text, span(of: reference))
    }
    if let prefix = expression.as(PrefixOperatorExprSyntax.self) {
      return try lowerPrefix(prefix)
    }
    if let infix = expression.as(InfixOperatorExprSyntax.self) {
      return try lowerInfix(infix)
    }
    if let tuple = expression.as(TupleExprSyntax.self) {
      return try lowerTuple(tuple)
    }
    if let array = expression.as(ArrayExprSyntax.self) {
      let elements = try array.elements.map { try lowerExpression($0.expression) }
      return .sequence(elements, span(of: array))
    }
    if let dictionary = expression.as(DictionaryExprSyntax.self) {
      switch dictionary.content {
      case .colon:
        return .dictionaryLiteral([], span(of: dictionary))
      case .elements(let elements):
        let entries = try elements.map { element in
          ParsedDictionaryEntry(
            key: try lowerExpression(element.key),
            value: try lowerExpression(element.value)
          )
        }
        return .dictionaryLiteral(entries, span(of: dictionary))
      }
    }
    if let member = expression.as(MemberAccessExprSyntax.self) {
      return try lowerMemberAccess(member)
    }
    if let call = expression.as(FunctionCallExprSyntax.self) {
      return try lowerCall(call)
    }
    if let subscriptCall = expression.as(SubscriptCallExprSyntax.self) {
      return try lowerSubscript(subscriptCall)
    }
    if let ternary = expression.as(TernaryExprSyntax.self) {
      let condition = try lowerExpression(ternary.condition)
      let thenValue = try lowerExpression(ternary.thenExpression)
      let elseValue = try lowerExpression(ternary.elseExpression)
      return .conditional(
        condition: condition,
        thenValue: thenValue,
        elseValue: elseValue,
        span: span(of: ternary)
      )
    }
    if let sequence = expression.as(SequenceExprSyntax.self) {
      throw unfoldedSequence(sequence)
    }
    throw unsupportedExpression(firstTokenText(of: expression), at: span(of: expression))
  }

  /// A decimal literal that fits Int64, spelled the way `ASCII.normalizedDecimalDigits` accepts.
  /// Anything else — hex, binary, or an overflowing magnitude — is outside the subset.
  private func integer(from literal: IntegerLiteralExprSyntax) throws -> ParsedExpression {
    guard let digits = ASCII.normalizedDecimalDigits(literal.literal.text),
      let value = Int64(digits)
    else {
      throw unsupportedExpression(literal.literal.text, at: span(of: literal))
    }
    return .integer(value, span(of: literal))
  }

  /// Decoded by swift-syntax's own `representedLiteralValue` — escapes resolved, multiline
  /// combined, raw delimiters honored, exactly as the parsed program would see the value. That
  /// is what makes the lowering compiler-faithful: the pinned parser is the decoder, never a
  /// reimplementation of Swift's escape rules. An interpolated literal has no single value, so
  /// each text segment is decoded on its own by the same decoder — wrapped in a synthetic literal
  /// that keeps the original delimiters — and each expression segment is lowered like any other
  /// expression. The text-domain boundary on decoded values belongs to semantic resolution.
  private func string(from literal: StringLiteralExprSyntax) throws -> ParsedExpression {
    guard !literal.hasError else {
      throw unsupportedExpression("string literal", at: span(of: literal))
    }
    if let value = literal.representedLiteralValue { return .string(value, span(of: literal)) }
    var segments: [ParsedInterpolationSegment] = []
    for segment in literal.segments {
      switch segment {
      case .stringSegment(let text):
        let wrapped = StringLiteralExprSyntax(
          openingPounds: literal.openingPounds, openingQuote: literal.openingQuote,
          segments: [.stringSegment(text)], closingQuote: literal.closingQuote,
          closingPounds: literal.closingPounds)
        guard let value = wrapped.representedLiteralValue else {
          throw unsupportedExpression("string literal segment", at: span(of: text))
        }
        if !value.isEmpty { segments.append(.text(value)) }
      case .expressionSegment(let expression):
        guard expression.expressions.count == 1, let inner = expression.expressions.first,
          inner.label == nil
        else {
          throw unsupportedExpression("formatted interpolation", at: span(of: expression))
        }
        segments.append(.expression(try lowerExpression(inner.expression)))
      }
    }
    return .interpolation(segments, span(of: literal))
  }

  private func lowerPrefix(_ node: PrefixOperatorExprSyntax) throws -> ParsedExpression {
    let operation = node.operator.text
    guard operation == "!" || operation == "-" else {
      throw unsupportedExpression(operation, at: span(of: node.operator))
    }
    // Swift treats the directly prefixed spelling of Int.min as one integer literal. Lowering
    // the positive magnitude first would reject it because 2^63 does not fit the Int64 carrier;
    // representing it as unary negation would instead model a runtime overflow.
    if operation == "-", let literal = node.expression.as(IntegerLiteralExprSyntax.self),
      node.operator.endPosition == literal.position,
      ASCII.isInt64MinimumMagnitude(literal.literal.text)
    {
      return .integer(Int64.min, span(of: node))
    }
    let operand = try lowerExpression(node.expression)
    return .unary(operation, operand, joined(span(of: node.operator), operand.span))
  }

  private func lowerInfix(_ node: InfixOperatorExprSyntax) throws -> ParsedExpression {
    if node.operator.is(AssignmentExprSyntax.self) {
      throw unsupportedExpression("=", at: span(of: node.operator))
    }
    guard let operatorNode = node.operator.as(BinaryOperatorExprSyntax.self) else {
      throw unsupportedExpression(firstTokenText(of: node.operator), at: span(of: node.operator))
    }
    let operation = operatorNode.operator.text
    // A range is what a `for` loop walks, not a value; the loop head reads the operator itself.
    guard operation != "..<" && operation != "..." else {
      throw unsupportedExpression(operation, at: span(of: operatorNode))
    }
    let left = try lowerExpression(node.leftOperand)
    let right = try lowerExpression(node.rightOperand)
    return .binary(operation, left, right, joined(left.span, right.span))
  }

  /// Parentheses group only: the inner expression is returned unwrapped and keeps its own span
  /// rather than gaining one that covers the brackets. Any other tuple is outside the subset.
  private func lowerTuple(_ node: TupleExprSyntax) throws -> ParsedExpression {
    guard node.elements.count == 1, let element = node.elements.first, element.label == nil else {
      throw unsupportedExpression("(", at: span(of: node))
    }
    return try lowerExpression(element.expression)
  }

  private func lowerMemberAccess(_ node: MemberAccessExprSyntax) throws -> ParsedExpression {
    guard node.declName.argumentNames == nil else {
      throw unsupportedExpression(node.declName.baseName.text, at: span(of: node.declName))
    }
    let name = node.declName.baseName.text
    guard let base = node.base else {
      return .implicitMember(name, span(of: node))
    }
    let lowered = try lowerExpression(base)
    return .member(lowered, name, joined(lowered.span, span(of: node.declName)))
  }

  private func lowerCall(_ node: FunctionCallExprSyntax) throws -> ParsedExpression {
    guard node.trailingClosure == nil, node.additionalTrailingClosures.isEmpty else {
      throw unsupportedExpression("{", at: span(of: node))
    }
    let callee = try lowerExpression(node.calledExpression)
    let arguments = try node.arguments.map { argument in
      ParsedArgument(label: argument.label?.text, value: try lowerExpression(argument.expression))
    }
    return .call(callee, arguments, span(of: node))
  }

  private func lowerSubscript(_ node: SubscriptCallExprSyntax) throws -> ParsedExpression {
    guard node.trailingClosure == nil, node.arguments.count == 1,
      let argument = node.arguments.first, argument.label == nil
    else {
      throw unsupportedExpression("[", at: span(of: node))
    }
    let base = try lowerExpression(node.calledExpression)
    let index = try lowerExpression(argument.expression)
    return .subscriptAccess(base, index, span(of: node))
  }

  /// A sequence the operator folder left flat means folding failed there — an unknown operator,
  /// or adjacent operators with no defined grouping. The recorded fold error names the reason;
  /// inventing a grouping instead would assign the text a meaning Swift never gave it.
  private func unfoldedSequence(_ node: SequenceExprSyntax) -> LoweringError {
    let nodeSpan = span(of: node)
    let reason =
      foldErrors.message(overlapping: nodeSpan)
      ?? "its operators have no defined grouping in the Swift operator table"
    return LoweringError(
      code: "semantic.expression.unsupported",
      message: "Operator sequence could not be folded: \(reason).",
      span: nodeSpan
    )
  }
}
