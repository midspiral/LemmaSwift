// The expression language the prover backends read, and the operators it is spelled in.
// Lowered from `TypedExpression`; the overflow and non-zero flags survive the trip because
// `render` turns each one it finds into a separate proof obligation.

/// An expression carrying the type `lower` already settled on, so no backend re-infers it.
public struct VerificationExpression: Codable, Equatable, Sendable {
  public let kind: VerificationExpressionKind
  public let type: VerificationType
  public let span: SourceSpan

  public init(kind: VerificationExpressionKind, type: VerificationType, span: SourceSpan) {
    self.kind = kind
    self.type = type
    self.span = span
  }
}

/// A constructor/integer pair for a lowered raw enum operation.
public struct VerificationRawEnumCase: Codable, Equatable, Sendable {
  public let constructorName: String
  public let rawValue: VerificationRawValue

  public init(constructorName: String, rawValue: VerificationRawValue) {
    self.constructorName = constructorName
    self.rawValue = rawValue
  }
}

/// The expression forms a backend must handle. The two `binary` check flags are decided
/// during `lower`; each one that is `true` becomes its own proof obligation in `render`.
public indirect enum VerificationExpressionKind: Codable, Equatable, Sendable {
  case booleanLiteral(Bool)
  case integerLiteral(Int64)
  case nilLiteral
  /// One explicit `Some` layer introduced by Swift optional promotion.
  case optionalInjection(VerificationExpression)
  case variable(String)
  case result
  case sequenceLiteral([VerificationExpression])
  case unary(operator: VerificationUnaryOperator, operand: VerificationExpression)
  case binary(
    operator: VerificationBinaryOperator,
    left: VerificationExpression,
    right: VerificationExpression,
    requiresOverflowCheck: Bool,
    requiresNonZeroCheck: Bool
  )
  case sequenceCount(VerificationExpression)
  case subscriptAccess(sequence: VerificationExpression, index: VerificationExpression)
  case call(symbolID: String, kind: VerificationCallKind, arguments: [VerificationExpression])
  /// One value selected by a condition — Dafny's `if condition then thenValue else elseValue`.
  case conditional(
    condition: VerificationExpression,
    thenValue: VerificationExpression,
    elseValue: VerificationExpression
  )
  case quantifier(
    VerificationQuantifier,
    binder: String,
    binderType: IntegerVerificationType,
    body: VerificationExpression
  )
  case fieldAccess(base: VerificationExpression, field: String)
  case stringLiteral(String)
  case characterLiteral(UInt8)
  case text(VerificationTextOperation, operands: [VerificationExpression])
  case sequenceQuantifier(
    VerificationQuantifier,
    sequence: VerificationExpression,
    binder: String,
    body: VerificationExpression
  )
  case constructor(name: String, arguments: [VerificationExpression])
  case enumRawValue(base: VerificationExpression, cases: [VerificationRawEnumCase])
  case rawEnumInitialization(
    rawValue: VerificationExpression,
    cases: [VerificationRawEnumCase]
  )
  case dictionaryLiteral([VerificationDictionaryEntry])
  case setLiteral([VerificationExpression])
  case dictionaryLookup(
    dictionary: VerificationExpression,
    key: VerificationExpression,
    default: VerificationExpression?
  )
  case dictionaryKeys(VerificationExpression)
  case collectionContains(
    collection: VerificationExpression,
    element: VerificationExpression
  )
}

extension VerificationExpression {
  /// The immediate expression children in one deterministic structural order. Backends use this
  /// for analyses that care only about the tree, while printers and executable normalization
  /// still switch on `kind` when a node has language-specific evaluation behavior.
  ///
  /// Keeping this switch exhaustive makes a new Verification IR expression choose its traversal
  /// once instead of relying on several backend-local recursive switches to stay in sync.
  public var directChildren: [VerificationExpression] {
    switch kind {
    case .booleanLiteral, .integerLiteral, .nilLiteral, .variable, .result, .stringLiteral,
      .characterLiteral:
      []
    case .sequenceLiteral(let children), .setLiteral(let children),
      .constructor(_, let children), .text(_, let children):
      children
    case .optionalInjection(let child), .unary(_, let child), .sequenceCount(let child),
      .dictionaryKeys(let child),
      .fieldAccess(let child, _), .enumRawValue(let child, _),
      .rawEnumInitialization(let child, _):
      [child]
    case .binary(_, let left, let right, _, _), .subscriptAccess(let left, let right),
      .collectionContains(let left, let right):
      [left, right]
    case .conditional(let condition, let thenValue, let elseValue):
      [condition, thenValue, elseValue]
    case .call(_, _, let arguments):
      arguments
    case .quantifier(_, _, _, let body):
      [body]
    case .sequenceQuantifier(_, let sequence, _, let body):
      [sequence, body]
    case .dictionaryLiteral(let entries):
      entries.flatMap { [$0.key, $0.value] }
    case .dictionaryLookup(let dictionary, let key, let fallback):
      [dictionary, key] + (fallback.map { [$0] } ?? [])
    }
  }
}

/// Case names are the on-disk spelling: renaming one changes the emitted JSON.
/// Case names are the on-disk spelling.
public enum VerificationTextOperation: String, Codable, Equatable, Sendable {
  case concat
  case less
  case lessOrEqual
  case greater
  case greaterOrEqual
  case isEmpty
  case hasPrefix
  case hasSuffix
  case utf8Count
  case unicodeScalarCount
  case canonicalEqual
  case canonicalNotEqual
  case graphemeCount
  case integerDescription
  case booleanDescription
  case characterToString
  case clusters
  case firstCluster
  case lastCluster
  case prefixClusters
  case dropFirstClusters
  case dropLastClusters
  case containsCluster
}

public struct VerificationDictionaryEntry: Codable, Equatable, Sendable {
  public let key: VerificationExpression
  public let value: VerificationExpression

  public init(key: VerificationExpression, value: VerificationExpression) {
    self.key = key
    self.value = value
  }
}

/// Which way a quantifier ranges. Case names are the on-disk spelling.
public enum VerificationQuantifier: String, Codable, Equatable, Sendable {
  case forAll
  case exists
}

public enum VerificationUnaryOperator: String, Codable, Equatable, Sendable {
  case logicalNot
  case negate
}

/// Case names are the on-disk spelling. `implies` and `equivalent` have no Swift operator
/// and reach here only from contract annotations.
public enum VerificationBinaryOperator: String, Codable, Equatable, Sendable {
  case add
  case subtract
  case multiply
  case divide
  case remainder
  case bitwiseAnd
  case shiftLeft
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

/// Whether a callee is verified alongside this module or merely trusted through its
/// contract. A backend must not inline the body of an `externalContract` call.
public enum VerificationCallKind: String, Codable, Equatable, Sendable {
  case verifiedFunction
  case externalContract
}
