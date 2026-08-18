struct ParsedToken: Sendable {
  let text: String
  let span: SourceSpan
  let isMissing: Bool
}

indirect enum ParsedExpression: Sendable {
  case boolean(Bool, SourceSpan)
  case integer(Int64, SourceSpan)
  case nilLiteral(SourceSpan)
  case identifier(String, SourceSpan)
  case result(SourceSpan)
  case unsupported(String, SourceSpan)
  case sequence([ParsedExpression], SourceSpan)
  case unary(String, ParsedExpression, SourceSpan)
  case binary(String, ParsedExpression, ParsedExpression, SourceSpan)
  case member(ParsedExpression, String, SourceSpan)
  case subscriptAccess(ParsedExpression, ParsedExpression, SourceSpan)
  case call(ParsedExpression, [ParsedExpression], SourceSpan)

  var span: SourceSpan {
    switch self {
    case .boolean(_, let span), .integer(_, let span), .nilLiteral(let span),
      .identifier(_, let span), .result(let span), .unsupported(_, let span),
      .sequence(_, let span), .unary(_, _, let span),
      .binary(_, _, _, let span), .member(_, _, let span), .subscriptAccess(_, _, let span),
      .call(_, _, let span):
      span
    }
  }

  var isIntegerLiteral: Bool {
    if case .integer = self { return true }
    return false
  }
}

indirect enum ParsedStatement: Sendable {
  case local(
    name: String,
    isMutable: Bool,
    annotation: RawTypeReference?,
    initializer: ParsedExpression,
    span: SourceSpan
  )
  case assignment(name: String, value: ParsedExpression, span: SourceSpan)
  case ifElse(
    condition: ParsedExpression,
    thenBody: [ParsedStatement],
    elseBody: [ParsedStatement],
    span: SourceSpan
  )
  case `return`(ParsedExpression?, SourceSpan)
  case expression(ParsedExpression)

  var span: SourceSpan {
    switch self {
    case .local(_, _, _, _, let span), .assignment(_, _, let span),
      .ifElse(_, _, _, let span), .return(_, let span):
      span
    case .expression(let expression): expression.span
    }
  }
}

struct RawBodyParseError: Error, Sendable {
  let code: String
  let message: String
  let span: SourceSpan
}

struct RawBodyParser {
  private let tokens: [ParsedToken]
  private var index = 0

  init(body: RawBody) throws {
    guard let syntax = body.syntax else {
      throw RawBodyParseError(
        code: "semantic.body.missing-syntax",
        message: "The selected declaration has no preserved body syntax.",
        span: SourceSpan(
          file: "<unknown>",
          start: SourcePosition(utf8Offset: 0, line: 1, column: 1),
          end: SourcePosition(utf8Offset: 0, line: 1, column: 1)
        )
      )
    }
    tokens = Self.tokens(in: syntax)
  }

  mutating func parse() throws -> [ParsedStatement] {
    guard !tokens.isEmpty else { return [] }
    if tokens.contains(where: \.isMissing) {
      throw error(
        code: "semantic.body.missing-token",
        message: "The selected declaration contains parser-recovery tokens."
      )
    }
    guard consumeIf("{") else {
      throw error(
        code: "semantic.body.expected-block",
        message: "A selected declaration body must be a Swift code block."
      )
    }
    let statements = try parseBlockContents()
    guard isAtEnd else {
      throw error(
        code: "semantic.body.trailing-syntax",
        message: "Unsupported syntax follows the selected declaration body."
      )
    }
    return statements
  }

  private mutating func parseBlockContents() throws -> [ParsedStatement] {
    var statements: [ParsedStatement] = []
    while !isAtEnd, currentText != "}" {
      statements.append(try parseStatement())
      _ = consumeIf(";")
    }
    guard consumeIf("}") else {
      throw error(
        code: "semantic.body.unclosed-block",
        message: "Expected '}' to close the Swift code block."
      )
    }
    return statements
  }

  private mutating func parseStatement() throws -> ParsedStatement {
    guard let token = current else {
      throw error(code: "semantic.body.expected-statement", message: "Expected a Swift statement.")
    }
    switch token.text {
    case "let", "var":
      advance()
      let isMutable = token.text == "var"
      let name = try consumeIdentifier("Expected a local variable name after '\(token.text)'.")
      var annotation: RawTypeReference?
      if consumeIf(":") {
        annotation = try parseTypeReference()
      }
      guard consumeIf("=") else {
        throw error(
          code: "semantic.local.uninitialized",
          message: "Local bindings in the verification subset require an initializer."
        )
      }
      let initializer = try parseExpression()
      return .local(
        name: name.text,
        isMutable: isMutable,
        annotation: annotation,
        initializer: initializer,
        span: joined(token.span, initializer.span)
      )
    case "return":
      advance()
      if isStatementBoundary {
        return .return(nil, token.span)
      }
      let expression = try parseExpression()
      return .return(expression, joined(token.span, expression.span))
    case "if":
      advance()
      let condition = try parseExpression()
      guard consumeIf("{") else {
        throw error(
          code: "semantic.if.expected-block",
          message: "An if statement in the verification subset requires a braced body."
        )
      }
      let thenBody = try parseBlockContents()
      var elseBody: [ParsedStatement] = []
      var endSpan = thenBody.last?.span ?? condition.span
      if consumeIf("else") {
        guard consumeIf("{") else {
          throw error(
            code: "semantic.if.else-if",
            message: "'else if' is outside the initial verification subset."
          )
        }
        elseBody = try parseBlockContents()
        endSpan = elseBody.last?.span ?? endSpan
      }
      return .ifElse(
        condition: condition,
        thenBody: thenBody,
        elseBody: elseBody,
        span: joined(token.span, endSpan)
      )
    default:
      if isIdentifier(token.text), peekText == "=" {
        advance()
        _ = consumeIf("=")
        let value = try parseExpression()
        return .assignment(name: token.text, value: value, span: joined(token.span, value.span))
      }
      return .expression(try parseExpression())
    }
  }

  private mutating func parseTypeReference() throws -> RawTypeReference {
    if consumeIf("[") {
      let element = try parseTypeReference()
      guard consumeIf("]") else {
        throw error(code: "semantic.type.unclosed-array", message: "Expected ']' in an array type.")
      }
      let optional = consumeIf("?")
      let array = RawTypeReference(
        kind: .array,
        spelling: "[\(element.spelling)]",
        children: [element]
      )
      guard optional else { return array }
      return RawTypeReference(
        kind: .optional,
        spelling: "\(array.spelling)?",
        children: [array]
      )
    }

    let name = try consumeIdentifier("Expected an explicit local type after ':'.")
    let named = RawTypeReference(kind: .named, spelling: name.text, name: name.text)
    guard consumeIf("?") else { return named }
    return RawTypeReference(kind: .optional, spelling: "\(name.text)?", children: [named])
  }

  private mutating func parseExpression(minimumPrecedence: Int = 0) throws -> ParsedExpression {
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
      advance()
      let operand = try parseExpression(minimumPrecedence: 9)
      return .unary(token.text, operand, joined(token.span, operand.span))
    case "(":
      advance()
      let expression = try parseExpression()
      guard consumeIf(")") else {
        throw error(code: "semantic.expression.unclosed-paren", message: "Expected ')' in expression.")
      }
      return expression
    case "[":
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
      return .sequence(elements, joined(token.span, previousSpan ?? token.span))
    default:
      if let value = Int64(token.text) {
        advance()
        return .integer(value, token.span)
      }
      guard isIdentifier(token.text) else {
        throw error(
          code: "semantic.expression.unsupported",
          message: "Expression token '\(token.text)' is outside the verification subset."
        )
      }
      advance()
      return .identifier(token.text, token.span)
    }
  }

  private mutating func parsePostfix(_ initial: ParsedExpression) throws -> ParsedExpression {
    var expression = initial
    while true {
      if consumeIf(".") {
        let member = try consumeIdentifier("Expected a member name after '.'.")
        expression = .member(expression, member.text, joined(expression.span, member.span))
      } else if consumeIf("[") {
        let indexExpression = try parseExpression()
        guard consumeIf("]") else {
          throw error(
            code: "semantic.expression.unclosed-subscript",
            message: "Expected ']' after a subscript index."
          )
        }
        expression = .subscriptAccess(
          expression,
          indexExpression,
          joined(expression.span, previousSpan ?? indexExpression.span)
        )
      } else if consumeIf("(") {
        var arguments: [ParsedExpression] = []
        if !consumeIf(")") {
          repeat {
            arguments.append(try parseExpression())
          } while consumeIf(",")
          guard consumeIf(")") else {
            throw error(
              code: "semantic.expression.unclosed-call",
              message: "Expected ')' after call arguments."
            )
          }
        }
        expression = .call(expression, arguments, joined(expression.span, previousSpan ?? expression.span))
      } else {
        return expression
      }
    }
  }

  private var isStatementBoundary: Bool {
    guard let text = currentText else { return true }
    return text == "}" || text == ";" || text == "else"
  }

  private var current: ParsedToken? {
    guard index < tokens.count else { return nil }
    return tokens[index]
  }

  private var currentText: String? { current?.text }

  private var peekText: String? {
    guard index + 1 < tokens.count else { return nil }
    return tokens[index + 1].text
  }

  private var previousSpan: SourceSpan? {
    guard index > 0, index - 1 < tokens.count else { return nil }
    return tokens[index - 1].span
  }

  private var isAtEnd: Bool { index >= tokens.count }

  private mutating func advance() {
    if !isAtEnd { index += 1 }
  }

  @discardableResult
  private mutating func consumeIf(_ text: String) -> Bool {
    guard currentText == text else { return false }
    advance()
    return true
  }

  private mutating func consumeIdentifier(_ message: String) throws -> ParsedToken {
    guard let token = current, isIdentifier(token.text) else {
      throw error(code: "semantic.syntax.expected-identifier", message: message)
    }
    advance()
    return token
  }

  private func error(code: String, message: String) -> RawBodyParseError {
    RawBodyParseError(code: code, message: message, span: current?.span ?? tokens.last?.span ?? emptySpan)
  }

  private var emptySpan: SourceSpan {
    SourceSpan(
      file: "<unknown>",
      start: SourcePosition(utf8Offset: 0, line: 1, column: 1),
      end: SourcePosition(utf8Offset: 0, line: 1, column: 1)
    )
  }

  private func joined(_ start: SourceSpan, _ end: SourceSpan) -> SourceSpan {
    SourceSpan(file: start.file, start: start.start, end: end.end)
  }

  private func isIdentifier(_ text: String) -> Bool {
    guard let first = text.utf8.first else { return false }
    guard isIdentifierStart(first) else { return false }
    return text.utf8.dropFirst().allSatisfy { isIdentifierStart($0) || ($0 >= 48 && $0 <= 57) }
  }

  private func isIdentifierStart(_ byte: UInt8) -> Bool {
    (byte >= 65 && byte <= 90) || (byte >= 97 && byte <= 122) || byte == 95
  }

  private static func tokens(in node: RawSyntaxNode) -> [ParsedToken] {
    let own = node.token.map {
      [ParsedToken(text: $0.text, span: node.span, isMissing: $0.isMissing)]
    } ?? []
    return own + node.children.flatMap(tokens)
  }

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
    "*": 8,
    "/": 8,
    "%": 8,
  ]
}
