/// A stable, inspectable description of the compiler evidence LemmaSwift would
/// like to ask for before trusting semantic names, inferred expression types, or
/// protocol witnesses. This is a request plan, not proof evidence: verifier
/// behavior does not change until a later producer fills these requests.
public struct CompilerBindingPlan: Codable, Equatable, Sendable {
  public static let schemaVersion = 1

  public let schemaVersion: Int
  public let mode: CompilerBindingPlanMode
  public let producer: CompilerBindingProducer
  public let inputs: [CompilerBindingInput]
  public let queries: [CompilerBindingQuery]
  public let diagnostics: [CompilerDiagnostic]
  public let summary: CompilerBindingSummary

  public init(
    mode: CompilerBindingPlanMode = .queryPlan,
    producer: CompilerBindingProducer,
    inputs: [CompilerBindingInput],
    queries: [CompilerBindingQuery],
    diagnostics: [CompilerDiagnostic],
    summary: CompilerBindingSummary
  ) {
    self.schemaVersion = Self.schemaVersion
    self.mode = mode
    self.producer = producer
    self.inputs = inputs
    self.queries = queries
    self.diagnostics = diagnostics
    self.summary = summary
  }
}

public enum CompilerBindingPlanMode: String, Codable, Equatable, Sendable {
  case queryPlan
}

public struct CompilerBindingProducer: Codable, Equatable, Sendable {
  public let rawIRSchemaVersion: Int
  public let sourceCount: Int

  public init(rawIRSchemaVersion: Int, sourceCount: Int) {
    self.rawIRSchemaVersion = rawIRSchemaVersion
    self.sourceCount = sourceCount
  }
}

public struct CompilerBindingInput: Codable, Equatable, Sendable {
  public let moduleName: String?
  public let sourcePath: String
  public let sourceHash: String
  public let imports: [String]
  public let hasPotentialDeclarationMacros: Bool

  public init(
    moduleName: String?,
    sourcePath: String,
    sourceHash: String,
    imports: [String],
    hasPotentialDeclarationMacros: Bool
  ) {
    self.moduleName = moduleName
    self.sourcePath = sourcePath
    self.sourceHash = sourceHash
    self.imports = imports
    self.hasPotentialDeclarationMacros = hasPotentialDeclarationMacros
  }
}

public struct CompilerBindingQuery: Codable, Equatable, Sendable {
  public let id: String
  public let kind: CompilerBindingQueryKind
  public let reason: CompilerBindingQueryReason
  public let sourcePath: String
  public let span: SourceSpan
  public let writtenName: String?
  public let context: CompilerBindingContext?

  public init(
    id: String,
    kind: CompilerBindingQueryKind,
    reason: CompilerBindingQueryReason,
    sourcePath: String,
    span: SourceSpan,
    writtenName: String?,
    context: CompilerBindingContext?
  ) {
    self.id = id
    self.kind = kind
    self.reason = reason
    self.sourcePath = sourcePath
    self.span = span
    self.writtenName = writtenName
    self.context = context
  }
}

public struct CompilerBindingContext: Codable, Equatable, Sendable {
  public let declarationSymbolID: String
  public let declarationKind: RawDeclarationKind
  public let declarationName: String

  public init(
    declarationSymbolID: String,
    declarationKind: RawDeclarationKind,
    declarationName: String
  ) {
    self.declarationSymbolID = declarationSymbolID
    self.declarationKind = declarationKind
    self.declarationName = declarationName
  }
}

public enum CompilerBindingQueryKind: String, Codable, Equatable, Sendable {
  case cursorInfo
  case expressionType
  case conformanceWitness
  case macroExpansion
  case references
}

public enum CompilerBindingQueryReason: String, Codable, Equatable, Sendable {
  case importIdentity
  case declarationIdentity
  case typeReference
  case inheritedTypeReference
  case genericParameterIdentity
  case conformanceRequirement
  case localBindingType
  case assignmentTarget
  case subscriptMutationTarget
  case valueReference
  case callTarget
  case memberTarget
  case operatorTarget
  case expressionResultType
  case contextualLiteralType
  case collectionLiteralType
  case closureType
  case switchSubjectType
  case switchCaseConstructor
  case revealTarget
  case typeRefinementTarget
  case macroExpansion
}

public struct CompilerBindingSummary: Codable, Equatable, Sendable {
  public let inputCount: Int
  public let queryCount: Int
  public let queriesByKind: [String: Int]
  public let queriesByReason: [String: Int]

  public init(
    inputCount: Int,
    queryCount: Int,
    queriesByKind: [String: Int],
    queriesByReason: [String: Int]
  ) {
    self.inputCount = inputCount
    self.queryCount = queryCount
    self.queriesByKind = queriesByKind
    self.queriesByReason = queriesByReason
  }
}
