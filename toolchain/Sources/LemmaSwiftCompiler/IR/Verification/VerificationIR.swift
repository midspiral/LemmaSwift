public indirect enum VerificationType: Codable, Equatable, Sendable {
  case void
  case boolean
  case boundedInteger(bits: Int, signed: Bool)
  case optional(VerificationType)
  case sequence(VerificationType)
  case named(String)
}

public struct VerificationSourceFile: Codable, Equatable, Sendable {
  public let sourcePath: String
  public let sourceHash: String

  public init(sourcePath: String, sourceHash: String) {
    self.sourcePath = sourcePath
    self.sourceHash = sourceHash
  }
}

public struct VerificationParameter: Codable, Equatable, Sendable {
  public let name: String
  public let type: VerificationType
  public let span: SourceSpan

  public init(name: String, type: VerificationType, span: SourceSpan) {
    self.name = name
    self.type = type
    self.span = span
  }
}

public enum VerificationUnaryOperator: String, Codable, Equatable, Sendable {
  case logicalNot
  case negate
}

public enum VerificationBinaryOperator: String, Codable, Equatable, Sendable {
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

public enum VerificationCallKind: String, Codable, Equatable, Sendable {
  case verifiedFunction
  case externalContract
}

public indirect enum VerificationExpressionKind: Codable, Equatable, Sendable {
  case booleanLiteral(Bool)
  case integerLiteral(Int64)
  case nilLiteral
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
}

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

public indirect enum VerificationStatement: Codable, Equatable, Sendable {
  case local(
    name: String,
    type: VerificationType,
    isMutable: Bool,
    initializer: VerificationExpression,
    span: SourceSpan
  )
  case assignment(name: String, value: VerificationExpression, span: SourceSpan)
  case ifElse(
    condition: VerificationExpression,
    thenBody: [VerificationStatement],
    elseBody: [VerificationStatement],
    span: SourceSpan
  )
  case `return`(VerificationExpression?, span: SourceSpan)
  case expression(VerificationExpression)
}

public struct VerificationContract: Codable, Equatable, Sendable {
  public let requires: [VerificationExpression]
  public let ensures: [VerificationExpression]

  public init(requires: [VerificationExpression], ensures: [VerificationExpression]) {
    self.requires = requires
    self.ensures = ensures
  }
}

public struct VerificationFunction: Codable, Equatable, Sendable {
  public let symbolID: String
  public let qualifiedName: String
  public let parameters: [VerificationParameter]
  public let returnType: VerificationType
  public let contract: VerificationContract
  public let body: [VerificationStatement]
  public let sourcePath: String
  public let sourceHash: String
  public let span: SourceSpan

  public init(
    symbolID: String,
    qualifiedName: String,
    parameters: [VerificationParameter],
    returnType: VerificationType,
    contract: VerificationContract,
    body: [VerificationStatement],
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

public struct VerificationModule: Codable, Equatable, Sendable {
  public static let schemaVersion = 2

  public let schemaVersion: Int
  public let name: String
  public let sourceHashes: [String]
  public let sourceFiles: [VerificationSourceFile]
  public let functions: [VerificationFunction]

  public init(
    name: String,
    sourceHashes: [String],
    functions: [VerificationFunction] = []
  ) {
    self.init(
      name: name,
      sourceFiles: sourceHashes.sorted().enumerated().map { index, hash in
        VerificationSourceFile(sourcePath: "<unknown-\(index)>", sourceHash: hash)
      },
      functions: functions
    )
  }

  public init(
    name: String,
    sourceFiles: [VerificationSourceFile],
    functions: [VerificationFunction] = []
  ) {
    schemaVersion = Self.schemaVersion
    self.name = name
    self.sourceFiles = sourceFiles.sorted { left, right in
      left.sourcePath == right.sourcePath
        ? left.sourceHash < right.sourceHash
        : left.sourcePath < right.sourcePath
    }
    sourceHashes = self.sourceFiles.map(\.sourceHash)
    self.functions = functions.sorted { left, right in
      left.symbolID == right.symbolID
        ? left.qualifiedName < right.qualifiedName
        : left.symbolID < right.symbolID
    }
  }
}
