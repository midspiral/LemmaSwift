// The backend-facing shape of one lowered module: its functions, their contracts, and the
// statements a prover has to discharge. Produced by `lower` from the typed IR and read by
// `render`, so stored property order here is observable JSON key order.

/// One lowering run's whole program. Source files and functions are sorted on construction
/// so the rendered proof text is byte-identical across runs that discovered them in a
/// different order.
public struct VerificationModule: Codable, Equatable, Sendable {
  public static let schemaVersion = 6

  public let schemaVersion: Int
  public let name: String
  public let integerModel: VerificationIntegerModel
  public let sourceHashes: [String]
  public let sourceFiles: [VerificationSourceFile]
  public let datatypes: [VerificationDatatype]
  public let functions: [VerificationFunction]

  /// For callers that kept only hashes and lost the paths they came from. Each hash gets a
  /// synthesised placeholder path so the sort in the designated initialiser stays total.
  public init(
    name: String,
    sourceHashes: [String],
    integerModel: VerificationIntegerModel = .mathematical,
    functions: [VerificationFunction] = []
  ) {
    self.init(
      name: name,
      integerModel: integerModel,
      sourceFiles: sourceHashes.sorted().enumerated().map { index, hash in
        VerificationSourceFile(sourcePath: "<unknown-\(index)>", sourceHash: hash)
      },
      datatypes: [],
      functions: functions
    )
  }

  /// `sourceHashes` is derived from the sorted `sourceFiles` rather than accepted from the
  /// caller, so the two views of provenance can never drift apart.
  public init(
    name: String,
    integerModel: VerificationIntegerModel = .mathematical,
    sourceFiles: [VerificationSourceFile],
    datatypes: [VerificationDatatype] = [],
    functions: [VerificationFunction] = []
  ) {
    schemaVersion = Self.schemaVersion
    self.name = name
    self.integerModel = integerModel
    self.sourceFiles = sourceFiles.sorted { left, right in
      left.sourcePath == right.sourcePath
        ? left.sourceHash < right.sourceHash
        : left.sourcePath < right.sourcePath
    }
    sourceHashes = self.sourceFiles.map(\.sourceHash)
    self.datatypes = datatypes.sorted { $0.symbolID < $1.symbolID }
    self.functions = functions.sorted { left, right in
      left.symbolID == right.symbolID
        ? left.qualifiedName < right.qualifiedName
        : left.symbolID < right.symbolID
    }
  }
}

/// A user-defined type the prover must know about, as one datatype with one constructor.
/// Only the shape matters here: a field is a name and a type, and nothing about Swift's storage
/// or mutability survives, because a prover has no use for either.
public struct VerificationDatatype: Codable, Equatable, Sendable {
  public let symbolID: String
  public let qualifiedName: String
  public let fields: [VerificationParameter]
  public let span: SourceSpan

  public init(
    symbolID: String,
    qualifiedName: String,
    fields: [VerificationParameter],
    span: SourceSpan
  ) {
    self.symbolID = symbolID
    self.qualifiedName = qualifiedName
    self.fields = fields
    self.span = span
  }
}

/// One proof obligation: a callable, the contract it claims, and the body that must satisfy
/// it. `sourcePath` and `sourceHash` travel with it so a generated proof can be shown stale
/// without re-reading the Swift source.
public struct VerificationFunction: Codable, Equatable, Sendable {
  public let symbolID: String
  public let qualifiedName: String
  public let parameters: [VerificationParameter]
  public let returnType: VerificationType
  public let contract: VerificationContract
  public let body: [VerificationStatement]
  /// Whether this callable is verified or merely trusted. A trusted callable has no body: its
  /// contract is taken as an axiom, so every caller must still discharge its preconditions while
  /// nothing ever checks that the implementation honours its postconditions.
  public let isTrusted: Bool
  public let declaredThrows: Bool
  public let declaredAsync: Bool
  public let role: VerificationCallableRole
  public let isOpaque: Bool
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
    isTrusted: Bool = false,
    declaredThrows: Bool = false,
    declaredAsync: Bool = false,
    role: VerificationCallableRole = .verified,
    isOpaque: Bool = false,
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
    self.declaredThrows = declaredThrows
    self.declaredAsync = declaredAsync
    self.role = role
    self.isOpaque = isOpaque
    self.sourcePath = sourcePath
    self.sourceHash = sourceHash
    self.span = span
  }
}

/// What a function assumes and what it promises. An empty list means `true`, not "unstated":
/// a function with no `requires` is verified for every input.
public struct VerificationContract: Codable, Equatable, Sendable {
  public let requires: [VerificationExpression]
  public let ensures: [VerificationExpression]
  public let decreases: VerificationExpression?

  public init(
    requires: [VerificationExpression],
    ensures: [VerificationExpression],
    decreases: VerificationExpression? = nil
  ) {
    self.requires = requires
    self.ensures = ensures
    self.decreases = decreases
  }
}

/// A parameter as the backend binds it. `lower` has already dropped the Swift external
/// label, because an argument label has no meaning to a prover.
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

/// The statement forms the renderer can emit.
public enum VerificationCallableRole: String, Codable, Equatable, Sendable {
  case verified
  case lemma
}

/// One arm of a match. An empty `constructorNames` is the wildcard arm. When more than one name is
/// listed every binder is nil: Dafny forbids binding inside a disjunctive pattern.
public struct VerificationMatchArm: Codable, Equatable, Sendable {
  public let constructorNames: [String]
  public let binders: [String?]
  public let body: [VerificationStatement]
  public let span: SourceSpan

  public init(
    constructorNames: [String], binders: [String?], body: [VerificationStatement], span: SourceSpan
  ) {
    self.constructorNames = constructorNames
    self.binders = binders
    self.body = body
    self.span = span
  }
}

/// The element a counted loop reads each iteration, when it walks a sequence rather than a range.
/// `sequence` always names a snapshot local, never the original expression: Swift iterates a copy.
public struct VerificationLoopElement: Codable, Equatable, Sendable {
  public let name: String
  public let type: VerificationType
  public let sequence: VerificationExpression

  public init(name: String, type: VerificationType, sequence: VerificationExpression) {
    self.name = name
    self.type = type
    self.sequence = sequence
  }
}

/// Case names are the on-disk spelling.
public enum VerificationProofStep: String, Codable, Equatable, Sendable {
  case assert
  case assume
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
  /// A checked extension of one mutable local sequence by one element.
  case sequenceAppend(name: String, value: VerificationExpression, span: SourceSpan)
  /// An `assert` or `assume` written above a statement. Both are proof steps rather than program
  /// steps: Swift runs neither. `assert` is a claim the prover must discharge; `assume` is an
  /// unproved assumption the author is taking on deliberately.
  case proofStep(VerificationProofStep, VerificationExpression, SourceSpan)
  /// Every `for` shape normalises here: a range walk with an optional element binding.
  case countedLoop(
    index: String,
    indexType: VerificationType,
    lower: VerificationExpression,
    upper: VerificationExpression,
    upperIsInclusive: Bool,
    element: VerificationLoopElement?,
    invariants: [VerificationExpression],
    body: [VerificationStatement],
    span: SourceSpan
  )
  case repeatLoop(
    body: [VerificationStatement],
    condition: VerificationExpression,
    invariants: [VerificationExpression],
    decreases: VerificationExpression,
    span: SourceSpan
  )
  case match(subject: VerificationExpression, arms: [VerificationMatchArm], span: SourceSpan)
  /// Named for what it means by this layer: control cannot reach here, and that is what is proved.
  case unreachableThrow(span: SourceSpan)
  case havoc(name: String, type: VerificationType, isDeclaration: Bool, span: SourceSpan)
  case ghostBinding(
    name: String,
    type: VerificationType,
    isMutable: Bool,
    initializer: VerificationExpression,
    span: SourceSpan
  )
  case ghostAssignment(name: String, value: VerificationExpression, span: SourceSpan)
  case reveal(symbolID: String, span: SourceSpan)
  case lemmaCall(symbolID: String, arguments: [VerificationExpression], span: SourceSpan)
  /// A loop, with the `//@ invariant` and `//@ decreases` written above it. Both travel with the
  /// loop rather than being inferred: an invariant is a claim the author makes, and a decreases
  /// measure is what makes termination provable.
  case whileLoop(
    condition: VerificationExpression,
    invariants: [VerificationExpression],
    decreases: VerificationExpression?,
    body: [VerificationStatement],
    span: SourceSpan
  )
  case ifElse(
    condition: VerificationExpression,
    thenBody: [VerificationStatement],
    elseBody: [VerificationStatement],
    span: SourceSpan
  )
  case `return`(VerificationExpression?, span: SourceSpan)
  case expression(VerificationExpression)
}

/// Where a function came from. The hash is what lets a proof result be reused across runs,
/// so it is stored beside the path rather than recomputed on demand.
public struct VerificationSourceFile: Codable, Equatable, Sendable {
  public let sourcePath: String
  public let sourceHash: String

  public init(sourcePath: String, sourceHash: String) {
    self.sourcePath = sourcePath
    self.sourceHash = sourceHash
  }
}
