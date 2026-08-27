// The expression tree a specification annotation parses into, plus the failure it can
// produce. This is the hand-off from the parse stage to semantic resolution: offsets are
// relative to the annotation text, not the file, so a span survives being re-anchored.

/// One node of a parsed specification. Property order is the encoded key order.
public struct SpecificationExpression: Codable, Equatable, Sendable {
  public let kind: SpecificationExpressionKind
  public let value: String?
  public let names: [String]
  /// The explicit type on a quantifier binder, when the source wrote one. Kept as source text
  /// until semantic resolution so an unsupported type is diagnosed rather than silently changed.
  public let binderType: String?
  public let children: [SpecificationExpression]
  public let span: RelativeSourceSpan

  public init(
    kind: SpecificationExpressionKind,
    value: String? = nil,
    names: [String] = [],
    binderType: String? = nil,
    children: [SpecificationExpression] = [],
    span: RelativeSourceSpan
  ) {
    self.kind = kind
    self.value = value
    self.names = names
    self.binderType = binderType
    self.children = children
    self.span = span
  }

  /// True when `\result` appears anywhere in the subtree, which only `ensures` may do.
  public var containsResult: Bool {
    kind == .result || children.contains(where: \.containsResult)
  }
}

/// The node kinds of a specification expression. The raw values are part of the emitted
/// JSON, so renaming a case changes published output.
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
  case conditional
  case quantifier
}

/// A specification that could not be parsed. The offset is a byte offset into the
/// annotation's argument text, so the frontend can re-anchor it onto the source line.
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
