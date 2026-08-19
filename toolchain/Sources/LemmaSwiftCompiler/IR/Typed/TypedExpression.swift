// The resolved expression tree. Every node carries its `SemanticType` and the overflow
// and divide-by-zero obligations the resolver decided are needed, so `lower` never has to
// re-derive them.

/// An expression together with the type and source span the resolver assigned it.
public struct TypedExpression: Codable, Equatable, Sendable {
  public let kind: TypedExpressionKind
  public let type: SemanticType
  public let span: SourceSpan

  public init(kind: TypedExpressionKind, type: SemanticType, span: SourceSpan) {
    self.kind = kind
    self.type = type
    self.span = span
  }
}

/// The shapes a resolved expression can take. `requiresOverflowCheck` and
/// `requiresNonZeroCheck` are decided here, at resolution time, and are the only
/// record of why the backend emits a proof obligation for an arithmetic operator.
/// Which way a quantifier ranges. Case names are the on-disk spelling.
public enum TypedQuantifier: String, Codable, Equatable, Sendable {
  case forAll
  case exists
}

public indirect enum TypedExpressionKind: Codable, Equatable, Sendable {
  case booleanLiteral(Bool)
  case integerLiteral(Int64)
  case nilLiteral
  case identifier(String)
  case result
  case sequenceLiteral([TypedExpression])
  case unary(operator: TypedUnaryOperator, operand: TypedExpression)
  case binary(
    operator: TypedBinaryOperator,
    left: TypedExpression,
    right: TypedExpression,
    requiresOverflowCheck: Bool,
    requiresNonZeroCheck: Bool
  )
  case sequenceCount(TypedExpression)
  case subscriptAccess(sequence: TypedExpression, index: TypedExpression)
  case call(TypedCall)
  /// Reading a stored property of a user-defined type.
  case fieldAccess(base: TypedExpression, field: String)
  /// Quantification over one integer binder, which exists only inside a contract.
  case quantifier(TypedQuantifier, binder: String, body: TypedExpression)
}

public enum TypedUnaryOperator: String, Codable, Equatable, Sendable {
  case logicalNot
  case negate
}

/// `implies` and `equivalent` have no Swift spelling — they come from the specification
/// language's `==>` and `<==>` and so appear only in contract expressions.
public enum TypedBinaryOperator: String, Codable, Equatable, Sendable {
  case add
  case subtract
  case multiply
  case divide
  case remainder
  case lessThan
  case lessThanOrEqual
  case greaterThan
  case greaterThanOrEqual
  case equal
  case notEqual
  case logicalAnd
  case logicalOr
  case implies
  case equivalent
}

/// A call to another verified function, or to one trusted through its contract alone.
public struct TypedCall: Codable, Equatable, Sendable {
  public let calleeSymbolID: String
  public let classification: TypedCallClassification
  public let arguments: [TypedExpression]

  public init(
    calleeSymbolID: String,
    classification: TypedCallClassification,
    arguments: [TypedExpression]
  ) {
    self.calleeSymbolID = calleeSymbolID
    self.classification = classification
    self.arguments = arguments
  }
}

/// `trustedExternal` callees are assumed to honour their contract; their bodies are
/// never verified.
public enum TypedCallClassification: String, Codable, Equatable, Sendable {
  case verifiedPure
  case trustedExternal
}
