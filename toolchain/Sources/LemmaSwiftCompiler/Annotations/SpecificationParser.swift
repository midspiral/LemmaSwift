public struct SpecificationParser: Sendable {
  public init() {}

  public func parse(_ source: String) throws -> SpecificationExpression {
    var parser = try Parser(source: source)
    return try parser.parse()
  }
}

private enum TokenKind: Equatable {
  case identifier(String)
  case integer(String)
  case string(String)
  case result
  case undefined
  case boolean(String)
  case symbol(String)
  case end
}

private struct Token: Equatable {
  let kind: TokenKind
  let start: Int
  let end: Int
}

private struct Lexer {
  private let bytes: [UInt8]
  private var index = 0

  init(source: String) {
    bytes = Array(source.utf8)
  }

  mutating func lex() throws -> [Token] {
    var tokens: [Token] = []

    while true {
      skipWhitespace()
      guard index < bytes.count else {
        tokens.append(Token(kind: .end, start: index, end: index))
        return tokens
      }

      let start = index
      let byte = bytes[index]

      if isIdentifierStart(byte) {
        index += 1
        while index < bytes.count, isIdentifierContinue(bytes[index]) {
          index += 1
        }
        let value = string(from: start, to: index)
        switch value {
        case "undefined": tokens.append(Token(kind: .undefined, start: start, end: index))
        case "true", "false": tokens.append(Token(kind: .boolean(value), start: start, end: index))
        default: tokens.append(Token(kind: .identifier(value), start: start, end: index))
        }
        continue
      }

      if isDigit(byte) {
        index += 1
        while index < bytes.count, isDigit(bytes[index]) {
          index += 1
        }
        tokens.append(
          Token(kind: .integer(string(from: start, to: index)), start: start, end: index))
        continue
      }

      if byte == ascii("\\") {
        let expected = Array("\\result".utf8)
        guard bytes[index...].starts(with: expected) else {
          throw SpecificationParseError(
            message: "Unknown escaped specification identifier", utf8Offset: start)
        }
        index += expected.count
        tokens.append(Token(kind: .result, start: start, end: index))
        continue
      }

      if byte == ascii("\"") {
        tokens.append(try lexString())
        continue
      }

      let operators = ["<==>", "!==", "===", "==>", "=>", "<=", ">=", "&&", "||", "==", "!="]
      if let matched = operators.first(where: { bytes[index...].starts(with: Array($0.utf8)) }) {
        index += matched.utf8.count
        tokens.append(Token(kind: .symbol(matched), start: start, end: index))
        continue
      }

      let singleSymbols = "()[],.!<>+-*/%"
      if singleSymbols.utf8.contains(byte) {
        index += 1
        tokens.append(Token(kind: .symbol(String(UnicodeScalar(byte))), start: start, end: index))
        continue
      }

      throw SpecificationParseError(
        message: "Unexpected character in specification", utf8Offset: start)
    }
  }

  private mutating func lexString() throws -> Token {
    let start = index
    index += 1
    var value: [UInt8] = []

    while index < bytes.count {
      let byte = bytes[index]
      index += 1

      if byte == ascii("\"") {
        return Token(
          kind: .string(String(decoding: value, as: UTF8.self)),
          start: start,
          end: index
        )
      }

      if byte == ascii("\\") {
        guard index < bytes.count else {
          throw SpecificationParseError(message: "Unterminated string escape", utf8Offset: index)
        }
        let escaped = bytes[index]
        index += 1
        switch escaped {
        case 110: value.append(10)
        case 114: value.append(13)
        case 116: value.append(9)
        case 92: value.append(92)
        case 34: value.append(34)
        default:
          throw SpecificationParseError(message: "Unsupported string escape", utf8Offset: index - 1)
        }
      } else {
        value.append(byte)
      }
    }

    throw SpecificationParseError(message: "Unterminated string literal", utf8Offset: start)
  }

  private mutating func skipWhitespace() {
    while index < bytes.count,
      bytes[index] == 32 || bytes[index] == 9 || bytes[index] == 10 || bytes[index] == 13
    {
      index += 1
    }
  }

  private func string(from start: Int, to end: Int) -> String {
    String(decoding: bytes[start..<end], as: UTF8.self)
  }

  private func isIdentifierStart(_ byte: UInt8) -> Bool {
    (byte >= 65 && byte <= 90) || (byte >= 97 && byte <= 122) || byte == 95
  }

  private func isIdentifierContinue(_ byte: UInt8) -> Bool {
    isIdentifierStart(byte) || isDigit(byte)
  }

  private func isDigit(_ byte: UInt8) -> Bool {
    byte >= 48 && byte <= 57
  }

  private func ascii(_ character: Character) -> UInt8 {
    String(character).utf8.first!
  }
}

private struct Parser {
  private let tokens: [Token]
  private var index = 0

  init(source: String) throws {
    var lexer = Lexer(source: source)
    tokens = try lexer.lex()
  }

  mutating func parse() throws -> SpecificationExpression {
    let expression = try parseExpression(minimumPrecedence: 0)
    guard case .end = current.kind else {
      throw error("Unexpected token after specification expression", at: current.start)
    }
    return expression
  }

  private mutating func parseExpression(minimumPrecedence: Int) throws -> SpecificationExpression {
    var left = try parsePrefix()
    left = try parsePostfix(left)

    while case .symbol(let operation) = current.kind,
      let precedence = Self.precedence[operation],
      precedence >= minimumPrecedence
    {
      advance()
      let nextMinimum = Self.rightAssociative.contains(operation) ? precedence : precedence + 1
      var right = try parseExpression(minimumPrecedence: nextMinimum)
      right = try parsePostfix(right)
      left = SpecificationExpression(
        kind: .binary,
        value: operation,
        children: [left, right],
        span: RelativeSourceSpan(
          startUTF8Offset: left.span.startUTF8Offset,
          endUTF8Offset: right.span.endUTF8Offset
        )
      )
    }

    return left
  }

  private mutating func parsePrefix() throws -> SpecificationExpression {
    let token = current

    switch token.kind {
    case .identifier(let name):
      advance()
      return SpecificationExpression(
        kind: .identifier,
        value: name,
        span: span(of: token)
      )
    case .integer(let value):
      advance()
      return SpecificationExpression(
        kind: .integerLiteral,
        value: value,
        span: span(of: token)
      )
    case .string(let value):
      advance()
      return SpecificationExpression(
        kind: .stringLiteral,
        value: value,
        span: span(of: token)
      )
    case .boolean(let value):
      advance()
      return SpecificationExpression(
        kind: .booleanLiteral,
        value: value,
        span: span(of: token)
      )
    case .undefined:
      advance()
      return SpecificationExpression(kind: .undefinedLiteral, span: span(of: token))
    case .result:
      advance()
      return SpecificationExpression(kind: .result, span: span(of: token))
    case .symbol("!"), .symbol("-"):
      guard case .symbol(let operation) = token.kind else { preconditionFailure() }
      advance()
      let operand = try parseExpression(minimumPrecedence: 9)
      return SpecificationExpression(
        kind: .unary,
        value: operation,
        children: [operand],
        span: RelativeSourceSpan(
          startUTF8Offset: token.start, endUTF8Offset: operand.span.endUTF8Offset)
      )
    case .symbol("("):
      if let lambda = try parseLambdaIfPresent() {
        return lambda
      }
      advance()
      let expression = try parseExpression(minimumPrecedence: 0)
      _ = try consume(symbol: ")")
      return expression
    default:
      throw error("Expected a specification expression", at: token.start)
    }
  }

  private mutating func parsePostfix(_ initial: SpecificationExpression) throws
    -> SpecificationExpression
  {
    var expression = initial

    while true {
      switch current.kind {
      case .symbol("."):
        advance()
        let nameToken = current
        guard case .identifier(let name) = nameToken.kind else {
          throw error("Expected member name after '.'", at: nameToken.start)
        }
        advance()
        expression = SpecificationExpression(
          kind: .memberAccess,
          value: name,
          children: [expression],
          span: RelativeSourceSpan(
            startUTF8Offset: expression.span.startUTF8Offset,
            endUTF8Offset: nameToken.end
          )
        )
      case .symbol("("):
        let start = expression.span.startUTF8Offset
        advance()
        var arguments: [SpecificationExpression] = []
        if !isCurrent(symbol: ")") {
          repeat {
            arguments.append(try parseExpression(minimumPrecedence: 0))
          } while consumeIf(symbol: ",") != nil
        }
        let close = try consume(symbol: ")")
        expression = makeCall(
          callee: expression,
          arguments: arguments,
          span: RelativeSourceSpan(startUTF8Offset: start, endUTF8Offset: close.end)
        )
      case .symbol("["):
        let start = expression.span.startUTF8Offset
        advance()
        let subscriptExpression = try parseExpression(minimumPrecedence: 0)
        let close = try consume(symbol: "]")
        expression = SpecificationExpression(
          kind: .subscriptAccess,
          children: [expression, subscriptExpression],
          span: RelativeSourceSpan(startUTF8Offset: start, endUTF8Offset: close.end)
        )
      default:
        return expression
      }
    }
  }

  private mutating func parseLambdaIfPresent() throws -> SpecificationExpression? {
    let savedIndex = index
    let open = current
    advance()
    var names: [String] = []

    if !isCurrent(symbol: ")") {
      while true {
        guard case .identifier(let name) = current.kind else {
          index = savedIndex
          return nil
        }
        names.append(name)
        advance()
        if consumeIf(symbol: ",") == nil { break }
      }
    }

    guard consumeIf(symbol: ")") != nil, consumeIf(symbol: "=>") != nil else {
      index = savedIndex
      return nil
    }

    let body = try parseExpression(minimumPrecedence: 0)
    return SpecificationExpression(
      kind: .lambda,
      names: names,
      children: [body],
      span: RelativeSourceSpan(startUTF8Offset: open.start, endUTF8Offset: body.span.endUTF8Offset)
    )
  }

  private func makeCall(
    callee: SpecificationExpression,
    arguments: [SpecificationExpression],
    span: RelativeSourceSpan
  ) -> SpecificationExpression {
    if callee.kind == .identifier,
      let quantifier = callee.value,
      quantifier == "forall" || quantifier == "exists",
      arguments.count == 2,
      arguments[0].kind == .identifier,
      let binder = arguments[0].value
    {
      return SpecificationExpression(
        kind: .quantifier,
        value: quantifier,
        names: [binder],
        children: [arguments[1]],
        span: span
      )
    }

    return SpecificationExpression(
      kind: .call,
      children: [callee] + arguments,
      span: span
    )
  }

  @discardableResult
  private mutating func consume(symbol: String) throws -> Token {
    guard case .symbol(let actual) = current.kind, actual == symbol else {
      throw error("Expected '\(symbol)'", at: current.start)
    }
    let token = current
    advance()
    return token
  }

  private mutating func consumeIf(symbol: String) -> Token? {
    guard case .symbol(let actual) = current.kind, actual == symbol else { return nil }
    let token = current
    advance()
    return token
  }

  private func isCurrent(symbol: String) -> Bool {
    current.kind == .symbol(symbol)
  }

  private var current: Token {
    tokens[index]
  }

  private mutating func advance() {
    if index < tokens.count - 1 { index += 1 }
  }

  private func span(of token: Token) -> RelativeSourceSpan {
    RelativeSourceSpan(startUTF8Offset: token.start, endUTF8Offset: token.end)
  }

  private func error(_ message: String, at offset: Int) -> SpecificationParseError {
    SpecificationParseError(message: message, utf8Offset: offset)
  }

  private static let precedence: [String: Int] = [
    "<==>": 1,
    "==>": 2,
    "||": 3,
    "&&": 4,
    "===": 5,
    "!==": 5,
    "==": 5,
    "!=": 5,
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

  private static let rightAssociative: Set<String> = ["==>"]
}
