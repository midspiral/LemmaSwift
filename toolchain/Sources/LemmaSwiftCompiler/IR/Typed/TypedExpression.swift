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
/// The text operations the subset admits, each a distinct node rather than a call, because none
/// of them is a function a user could have declared.
public enum TypedTextOperation: String, Codable, Equatable, Sendable {
  case concat
  case less
  case lessOrEqual
  case greater
  case greaterOrEqual
  case isEmpty
  case hasPrefix
  case hasSuffix
  /// `s.utf8.count`: the UTF-8 byte length — `|s|` where every scalar is one byte, a prelude
  /// length function otherwise.
  case utf8Count
  /// `s.unicodeScalars.count`: `|s|` in every profile, since a Dafny `char` is one scalar.
  case unicodeScalarCount
  /// Swift's `==`/`!=` on strings under a normalizing profile: equality of NFC normal forms.
  case canonicalEqual
  case canonicalNotEqual
  /// `s.count` under a segmenting profile: the number of extended grapheme clusters.
  case graphemeCount
  /// Interpolation segments: the decimal rendering of an integer, `true`/`false`, and a
  /// Character read as the String it is.
  case integerDescription
  case booleanDescription
  case characterToString
  /// The cluster APIs of a segmenting profile: `Array(s)`, `s.first`, `s.last`, `s.prefix(n)`,
  /// `s.dropFirst(n)`, `s.dropLast(n)`, and `s.contains(c)` for a Character `c`.
  case clusters
  case firstCluster
  case lastCluster
  case prefixClusters
  case dropFirstClusters
  case dropLastClusters
  case containsCluster
}

/// Which way a quantifier ranges. Case names are the on-disk spelling.
public enum TypedQuantifier: String, Codable, Equatable, Sendable {
  case forAll
  case exists
}

/// One arm of the finite correspondence between a raw enum's constructors and integers. This is
/// copied onto raw-value expressions so their meaning remains self-contained in serialized IR.
public struct TypedRawEnumCase: Codable, Equatable, Sendable {
  public let constructorQualifiedName: String
  public let rawValue: TypedRawValue

  public init(constructorQualifiedName: String, rawValue: TypedRawValue) {
    self.constructorQualifiedName = constructorQualifiedName
    self.rawValue = rawValue
  }
}

public indirect enum TypedExpressionKind: Codable, Equatable, Sendable {
  case booleanLiteral(Bool)
  case integerLiteral(Int64)
  case nilLiteral
  /// Swift's implicit promotion from a value to one optional layer around that value.
  /// Nested optional promotion is represented by nesting this node, so no backend has to
  /// reconstruct how many `some` constructors Swift inserted.
  case optionalInjection(TypedExpression)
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
  case stringLiteral(String)
  /// The ASCII code, not a Swift Character: the subset admits only characters that have one.
  case characterLiteral(UInt8)
  case text(TypedTextOperation, operands: [TypedExpression])
  /// `allSatisfy`/`contains(where:)` after the closure has been beta-reduced into a body — no
  /// closure value survives to this layer, because Dafny's arrow types are total and ours are not.
  case sequenceQuantifier(
    TypedQuantifier,
    sequence: TypedExpression,
    binder: String,
    body: TypedExpression
  )
  case enumCase(
    datatypeSymbolID: String,
    constructorQualifiedName: String,
    arguments: [TypedExpression]
  )
  /// The synthesized `RawRepresentable.rawValue` projection on an admitted integer raw enum.
  case enumRawValue(base: TypedExpression, cases: [TypedRawEnumCase])
  /// Swift's synthesized failable `Enum(rawValue:)` initializer.
  case rawEnumInitialization(rawValue: TypedExpression, cases: [TypedRawEnumCase])
  case dictionaryLiteral([TypedDictionaryEntry])
  case setLiteral([TypedExpression])
  case dictionaryLookup(dictionary: TypedExpression, key: TypedExpression, default: TypedExpression?)
  case dictionaryKeys(TypedExpression)
  case collectionContains(collection: TypedExpression, element: TypedExpression)
  /// Quantification over one mathematical integer binder, which exists only inside a contract.
  case quantifier(
    TypedQuantifier,
    binder: String,
    binderType: IntegerVerificationType,
    body: TypedExpression
  )
  /// One value selected by a condition. Dafny's `if condition then thenValue else elseValue`
  /// expression is the identical construct, so selection lowers with no obligation of its own.
  case conditional(
    condition: TypedExpression, thenValue: TypedExpression, elseValue: TypedExpression)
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

/// A call to another verified function, or to one trusted through its contract alone.
public struct TypedDictionaryEntry: Codable, Equatable, Sendable {
  public let key: TypedExpression
  public let value: TypedExpression

  public init(key: TypedExpression, value: TypedExpression) {
    self.key = key
    self.value = value
  }
}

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
