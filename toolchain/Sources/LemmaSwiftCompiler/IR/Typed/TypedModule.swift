// The program shape `resolve` produces: a module of typed functions, each with its
// contract and its statement body. Ordering is normalised on construction because the
// emitted JSON must be byte-identical across runs. `lower` walks this into the backend IR.

/// Every function one resolution run produced. Source files and functions are sorted
/// on construction so the module serialises deterministically.
/// A user-defined type as the resolver settled it: a name and the fields it holds.
public struct TypedDatatype: Codable, Equatable, Sendable {
  public let symbolID: String
  public let qualifiedName: String
  public let fields: [TypedParameter]
  public let span: SourceSpan

  public init(
    symbolID: String, qualifiedName: String, fields: [TypedParameter], span: SourceSpan
  ) {
    self.symbolID = symbolID
    self.qualifiedName = qualifiedName
    self.fields = fields
    self.span = span
  }
}

public struct TypedModule: Codable, Equatable, Sendable {
  public static let schemaVersion = 2

  public let schemaVersion: Int
  public let name: String
  public let sourceFiles: [TypedSourceFile]
  public let datatypes: [TypedDatatype]
  public let functions: [TypedFunction]

  public init(
    name: String,
    sourceFiles: [TypedSourceFile] = [],
    datatypes: [TypedDatatype] = [],
    functions: [TypedFunction] = []
  ) {
    schemaVersion = Self.schemaVersion
    self.name = name
    self.datatypes = datatypes.sorted { $0.symbolID < $1.symbolID }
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

/// A function that will become a verification obligation, carrying the source path and
/// hash so a stale proof can be detected without re-reading the source.
public struct TypedFunction: Codable, Equatable, Sendable {
  public let symbolID: String
  public let qualifiedName: String
  public let parameters: [TypedParameter]
  public let returnType: SemanticType
  public let contract: TypedContract
  public let body: [TypedStatement]
  /// Whether this callable is verified or merely trusted. A trusted callable has no body: its
  /// contract is taken as an axiom, so every caller must still discharge its preconditions while
  /// nothing ever checks that the implementation honours its postconditions.
  public let isTrusted: Bool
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
    isTrusted: Bool = false,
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
    self.isTrusted = isTrusted
    self.sourcePath = sourcePath
    self.sourceHash = sourceHash
    self.span = span
  }
}

/// A function's pre- and postconditions, already resolved to typed expressions.
public struct TypedContract: Codable, Equatable, Sendable {
  public let requires: [TypedExpression]
  public let ensures: [TypedExpression]

  public init(requires: [TypedExpression], ensures: [TypedExpression]) {
    self.requires = requires
    self.ensures = ensures
  }
}

/// The statement forms a verifiable body may use. Loops are deliberately absent: the
/// resolver rejects them rather than representing them here.
/// Case names are the on-disk spelling.
public enum TypedProofStep: String, Codable, Equatable, Sendable {
  case assert
  case assume
}

public indirect enum TypedStatement: Codable, Equatable, Sendable {
  case local(TypedLocalDeclaration)
  case assignment(name: String, value: TypedExpression, span: SourceSpan)
  /// An `assert` or `assume` written above a statement. Both are proof steps rather than program
  /// steps: Swift runs neither. `assert` is a claim the prover must discharge; `assume` is an
  /// unproved assumption the author is taking on deliberately.
  case proofStep(TypedProofStep, TypedExpression, SourceSpan)
  /// A loop, with the `//@ invariant` and `//@ decreases` written above it. Both travel with the
  /// loop rather than being inferred: an invariant is a claim the author makes, and a decreases
  /// measure is what makes termination provable.
  case whileLoop(
    condition: TypedExpression,
    invariants: [TypedExpression],
    decreases: TypedExpression?,
    body: [TypedStatement],
    span: SourceSpan
  )
  case ifElse(
    condition: TypedExpression,
    thenBody: [TypedStatement],
    elseBody: [TypedStatement],
    span: SourceSpan
  )
  case `return`(TypedExpression?, span: SourceSpan)
  case expression(TypedExpression)
}

extension TypedStatement {
  var span: SourceSpan {
    switch self {
    case .local(let local): local.span
    case .assignment(_, _, let span), .ifElse(_, _, _, let span), .return(_, let span),
      .whileLoop(_, _, _, _, let span), .proofStep(_, _, let span):
      span
    case .expression(let expression): expression.span
    }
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

/// The source a typed module was resolved from, identified by content hash.
public struct TypedSourceFile: Codable, Equatable, Sendable {
  public let sourcePath: String
  public let sourceHash: String

  public init(sourcePath: String, sourceHash: String) {
    self.sourcePath = sourcePath
    self.sourceHash = sourceHash
  }
}
