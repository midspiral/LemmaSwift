public enum SpecificationExpressionKind: String, Codable, Equatable, Sendable {
  case identifier
  case integerLiteral
  case stringLiteral
  case booleanLiteral
  case undefinedLiteral
  case result
  case unary
  case binary
  case memberAccess
  case subscriptAccess
  case call
  case lambda
  case quantifier
}

public struct SpecificationExpression: Codable, Equatable, Sendable {
  public let kind: SpecificationExpressionKind
  public let value: String?
  public let names: [String]
  public let children: [SpecificationExpression]
  public let span: RelativeSourceSpan

  public init(
    kind: SpecificationExpressionKind,
    value: String? = nil,
    names: [String] = [],
    children: [SpecificationExpression] = [],
    span: RelativeSourceSpan
  ) {
    self.kind = kind
    self.value = value
    self.names = names
    self.children = children
    self.span = span
  }

  public var containsResult: Bool {
    kind == .result || children.contains(where: \.containsResult)
  }
}

public struct SpecificationParseError: Error, Equatable, Sendable, CustomStringConvertible {
  public let message: String
  public let utf8Offset: Int

  public init(message: String, utf8Offset: Int) {
    self.message = message
    self.utf8Offset = utf8Offset
  }

  public var description: String {
    "\(message) at specification byte \(utf8Offset)"
  }
}
