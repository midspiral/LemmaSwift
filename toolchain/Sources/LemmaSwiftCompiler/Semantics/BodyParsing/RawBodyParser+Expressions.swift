// The expression grammar of the verification subset: precedence climbing over
// infix operators, with the prefix and postfix forms it bottoms out in.
// Every infix operator folds left here — see `binaryPrecedence`.

extension RawBodyParser {
  mutating func parseExpression(minimumPrecedence: Int = 0) throws -> ParsedExpression {
    var expression = try parsePrefix()
    expression = try parsePostfix(expression)

    while let operation = currentText,
      let precedence = Self.binaryPrecedence[operation], precedence >= minimumPrecedence
    {
      advance()
      let right = try parseExpression(minimumPrecedence: precedence + 1)
      expression = .binary(operation, expression, right, joined(expression.span, right.span))
    }
    return expression
  }

  /// Dispatches on the token that opens the expression. Each form below is handed
  /// that token and consumes it itself. The switch stays whole because every arm
  /// is one to three lines: it is a dispatch table, just spelled as a switch.
  private mutating func parsePrefix() throws -> ParsedExpression {
    guard let token = current else {
      throw error(code: "semantic.expression.expected", message: "Expected an expression.")
    }
    switch token.text {
    case "true", "false":
      advance()
      return .boolean(token.text == "true", token.span)
    case "nil":
      advance()
      return .nilLiteral(token.span)
    case "!", "-":
      return try parseUnary(operatorToken: token)
    case "(":
      return try parseParenthesized()
    case "[":
      return try parseArrayLiteral(openBracket: token)
    case ".":
      advance()
      let member = try consumeIdentifier("Expected an enum case name after '.'.")
      return .implicitMember(member.text, joined(token.span, member.span))
    default:
      return try parseIntegerOrIdentifier(token)
    }
  }

  /// Prefix `!` and `-` bind tighter than every infix operator in the table. The cutoff sits above
  /// the highest infix precedence (`<<` at 10), so a unary operand never absorbs an infix operator
  /// — `-a & b` folds `(-a) & b`, matching Swift.
  private mutating func parseUnary(operatorToken: ParsedToken) throws -> ParsedExpression {
    advance()
    // Swift treats the directly prefixed spelling of Int.min as one integer literal. Parsing the
    // positive magnitude first would reject it because 2^63 does not fit in ParsedExpression's
    // Int64 carrier; representing it as unary negation would instead model a runtime overflow.
    if operatorToken.text == "-", let magnitude = current,
      operatorToken.span.end.utf8Offset == magnitude.span.start.utf8Offset,
      ASCII.isInt64MinimumMagnitude(magnitude.text)
    {
      advance()
      return .integer(Int64.min, joined(operatorToken.span, magnitude.span))
    }
    let operand = try parseExpression(minimumPrecedence: 11)
    return .unary(operatorToken.text, operand, joined(operatorToken.span, operand.span))
  }

  /// Parentheses group only: the inner expression is returned unwrapped and keeps
  /// its own span rather than gaining one that covers the brackets.
  private mutating func parseParenthesized() throws -> ParsedExpression {
    advance()
    let expression = try parseExpression()
    guard consumeIf(")") else {
      throw error(
        code: "semantic.expression.unclosed-paren",
        message: "Expected ')' in expression."
      )
    }
    return expression
  }

  private mutating func parseArrayLiteral(openBracket: ParsedToken) throws -> ParsedExpression {
    advance()
    var elements: [ParsedExpression] = []
    if !consumeIf("]") {
      repeat {
        elements.append(try parseExpression())
      } while consumeIf(",")
      guard consumeIf("]") else {
        throw error(
          code: "semantic.expression.unclosed-array",
          message: "Expected ']' in an array literal."
        )
      }
    }
    return .sequence(elements, joined(openBracket.span, previousSpan ?? openBracket.span))
  }

  /// The fallback shapes: a decimal literal that fits Int64, otherwise a bare
  /// identifier. Anything else is outside the subset and is reported as such.
  private mutating func parseIntegerOrIdentifier(_ token: ParsedToken) throws -> ParsedExpression {
    if let digits = ASCII.normalizedDecimalDigits(token.text), let value = Int64(digits) {
      advance()
      return .integer(value, token.span)
    }
    guard ASCII.isIdentifier(token.text) else {
      throw error(
        code: "semantic.expression.unsupported",
        message: "Expression token '\(token.text)' is outside the verification subset."
      )
    }
    advance()
    return .identifier(token.text, token.span)
  }

  // MARK: - Postfix chains

  private mutating func parsePostfix(_ initial: ParsedExpression) throws -> ParsedExpression {
    var expression = initial
    while true {
      if consumeIf(".") {
        let member = try consumeIdentifier("Expected a member name after '.'.")
        expression = .member(expression, member.text, joined(expression.span, member.span))
      } else if consumeIf("[") {
        expression = try parseSubscriptSuffix(of: expression)
      } else if consumeIf("(") {
        expression = try parseCallSuffix(of: expression)
      } else {
        return expression
      }
    }
  }

  /// Called with '[' already consumed.
  private mutating func parseSubscriptSuffix(of base: ParsedExpression) throws -> ParsedExpression {
    let indexExpression = try parseExpression()
    guard consumeIf("]") else {
      throw error(
        code: "semantic.expression.unclosed-subscript",
        message: "Expected ']' after a subscript index."
      )
    }
    return .subscriptAccess(
      base,
      indexExpression,
      joined(base.span, previousSpan ?? indexExpression.span)
    )
  }

  /// Called with '(' already consumed.
  /// `label: value` when the next two tokens look like a Swift argument label, otherwise a bare
  /// expression. The lookahead is what distinguishes `f(x: 1)` from a bare identifier argument.
  private mutating func parseArgument() throws -> ParsedArgument {
    if let token = current, ASCII.isIdentifier(token.text), peekText == ":" {
      advance()
      advance()
      return ParsedArgument(label: token.text, value: try parseExpression())
    }
    return ParsedArgument(label: nil, value: try parseExpression())
  }

  private mutating func parseCallSuffix(of callee: ParsedExpression) throws -> ParsedExpression {
    var arguments: [ParsedArgument] = []
    if !consumeIf(")") {
      repeat {
        arguments.append(try parseArgument())
      } while consumeIf(",")
      guard consumeIf(")") else {
        throw error(
          code: "semantic.expression.unclosed-call",
          message: "Expected ')' after call arguments."
        )
      }
    }
    return .call(callee, arguments, joined(callee.span, previousSpan ?? callee.span))
  }

  /// Binding power per infix operator in the Swift-body grammar. Associativity is
  /// deliberately not encoded: `parseExpression` always recurses at
  /// `precedence + 1`, so every operator here folds left.
  ///
  /// The specification grammar in `Annotations/SpecificationParser` carries a
  /// table with the same entries today, but the two grammars are kept separate on
  /// purpose and are allowed to diverge — that one already folds `==>` right.
  private static let binaryPrecedence: [String: Int] = [
    "<==>": 1,
    "==>": 2,
    "||": 3,
    "&&": 4,
    "==": 5,
    "!=": 5,
    "===": 5,
    "!==": 5,
    "<": 6,
    "<=": 6,
    ">": 6,
    ">=": 6,
    "+": 7,
    "-": 7,
    // `&` is in Swift's MultiplicationPrecedence, alongside `*` `/` `%` — not a group of its own
    // between addition and multiplication. At 8 it made `a & b * c` fold `a & (b * c)` where Swift
    // folds `(a & b) * c`, a silent reinterpretation since both trees stay Int-typed. The lasting
    // fix is to fold with SwiftOperators rather than maintain this table by hand.
    "*": 9,
    "/": 9,
    "%": 9,
    "&": 9,
    "<<": 10,
  ]
}
