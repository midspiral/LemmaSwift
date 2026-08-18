public indirect enum SemanticType: Codable, Equatable, Sendable {
  case void
  case boolean
  case boundedInteger(bits: Int, signed: Bool)
  case optional(SemanticType)
  case sequence(SemanticType)
  case nominal(symbolID: String)

  public static let swiftInt = SemanticType.boundedInteger(bits: 64, signed: true)
  public static let swiftUInt8 = SemanticType.boundedInteger(bits: 8, signed: false)

  public var displayName: String {
    switch self {
    case .void: "Void"
    case .boolean: "Bool"
    case .boundedInteger(bits: 64, signed: true): "Int"
    case .boundedInteger(bits: 8, signed: false): "UInt8"
    case .boundedInteger(let bits, let signed): "\(signed ? "Int" : "UInt")\(bits)"
    case .optional(let wrapped): "\(wrapped.displayName)?"
    case .sequence(let element): "[\(element.displayName)]"
    case .nominal(let symbolID): symbolID
    }
  }

  public var isInteger: Bool {
    if case .boundedInteger = self { return true }
    return false
  }
}

public struct TypedSourceFile: Codable, Equatable, Sendable {
  public let sourcePath: String
  public let sourceHash: String

  public init(sourcePath: String, sourceHash: String) {
    self.sourcePath = sourcePath
    self.sourceHash = sourceHash
  }
}

public struct TypedParameter: Codable, Equatable, Sendable {
  public let externalName: String?
  public let localName: String
  public let type: SemanticType
  public let span: SourceSpan

  public init(externalName: String?, localName: String, type: SemanticType, span: SourceSpan) {
    self.externalName = externalName
    self.localName = localName
    self.type = type
    self.span = span
  }
}

public struct TypedLocalDeclaration: Codable, Equatable, Sendable {
  public let name: String
  public let type: SemanticType
  public let isMutable: Bool
  public let initializer: TypedExpression
  public let span: SourceSpan

  public init(
    name: String,
    type: SemanticType,
    isMutable: Bool,
    initializer: TypedExpression,
    span: SourceSpan
  ) {
    self.name = name
    self.type = type
    self.isMutable = isMutable
    self.initializer = initializer
    self.span = span
  }
}

public enum TypedUnaryOperator: String, Codable, Equatable, Sendable {
  case logicalNot
  case negate
}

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

public enum TypedCallClassification: String, Codable, Equatable, Sendable {
  case verifiedPure
  case trustedExternal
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
}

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

public indirect enum TypedStatement: Codable, Equatable, Sendable {
  case local(TypedLocalDeclaration)
  case assignment(name: String, value: TypedExpression, span: SourceSpan)
  case ifElse(
    condition: TypedExpression,
    thenBody: [TypedStatement],
    elseBody: [TypedStatement],
    span: SourceSpan
  )
  case `return`(TypedExpression?, span: SourceSpan)
  case expression(TypedExpression)
}

public struct TypedContract: Codable, Equatable, Sendable {
  public let requires: [TypedExpression]
  public let ensures: [TypedExpression]

  public init(requires: [TypedExpression], ensures: [TypedExpression]) {
    self.requires = requires
    self.ensures = ensures
  }
}

public struct TypedFunction: Codable, Equatable, Sendable {
  public let symbolID: String
  public let qualifiedName: String
  public let parameters: [TypedParameter]
  public let returnType: SemanticType
  public let contract: TypedContract
  public let body: [TypedStatement]
  public let sourcePath: String
  public let sourceHash: String
  public let span: SourceSpan

  public init(
    symbolID: String,
    qualifiedName: String,
    parameters: [TypedParameter],
    returnType: SemanticType,
    contract: TypedContract,
    body: [TypedStatement],
    sourcePath: String,
    sourceHash: String,
    span: SourceSpan
  ) {
    self.symbolID = symbolID
    self.qualifiedName = qualifiedName
    self.parameters = parameters
    self.returnType = returnType
    self.contract = contract
    self.body = body
    self.sourcePath = sourcePath
    self.sourceHash = sourceHash
    self.span = span
  }
}

public struct TypedModule: Codable, Equatable, Sendable {
  public static let schemaVersion = 2

  public let schemaVersion: Int
  public let name: String
  public let sourceFiles: [TypedSourceFile]
  public let functions: [TypedFunction]

  public init(
    name: String,
    sourceFiles: [TypedSourceFile] = [],
    functions: [TypedFunction] = []
  ) {
    schemaVersion = Self.schemaVersion
    self.name = name
    self.sourceFiles = sourceFiles.sorted { left, right in
      left.sourcePath == right.sourcePath
        ? left.sourceHash < right.sourceHash
        : left.sourcePath < right.sourcePath
    }
    self.functions = functions.sorted { left, right in
      left.symbolID == right.symbolID
        ? left.qualifiedName < right.qualifiedName
        : left.symbolID < right.symbolID
    }
  }
}
