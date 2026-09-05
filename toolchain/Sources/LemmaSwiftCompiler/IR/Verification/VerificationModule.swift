// The backend-facing shape of one lowered module: its functions, their contracts, and the
// statements a prover has to discharge. Produced by `lower` from the typed IR and read by
// `render`, so stored property order here is observable JSON key order.

/// A declaration the backend must render. Its position in the module is its position in the
/// Swift source; keeping both forms in one array prevents emission from regrouping by kind.
public enum VerificationDeclaration: Codable, Equatable, Sendable {
  case datatype(VerificationDatatype)
  case function(VerificationFunction)
}

/// One lowering run's whole program. Source files use a deterministic path order and
/// declarations preserve their source order within that file sequence.
public struct VerificationModule: Codable, Equatable, Sendable {
  public static let schemaVersion = 17

  public let schemaVersion: Int
  public let name: String
  public let integerModel: VerificationIntegerModel
  public let textProfile: VerificationTextProfile
  public let sourceHashes: [String]
  public let sourceFiles: [VerificationSourceFile]
  public let declarations: [VerificationDeclaration]

  public var datatypes: [VerificationDatatype] {
    declarations.compactMap { declaration in
      guard case .datatype(let datatype) = declaration else { return nil }
      return datatype
    }
  }

  public var functions: [VerificationFunction] {
    declarations.compactMap { declaration in
      guard case .function(let function) = declaration else { return nil }
      return function
    }
  }

  /// `sourceHashes` is derived from the sorted `sourceFiles` rather than accepted from the
  /// caller, so the two views of provenance can never drift apart.
  public init(
    name: String,
    integerModel: VerificationIntegerModel = .mathematical,
    textProfile: VerificationTextProfile = .asciiNoCR,
    sourceFiles: [VerificationSourceFile],
    declarations: [VerificationDeclaration] = []
  ) {
    schemaVersion = Self.schemaVersion
    self.name = name
    self.integerModel = integerModel
    self.textProfile = textProfile
    self.sourceFiles = sourceFiles.sorted { left, right in
      left.sourcePath == right.sourcePath
        ? left.sourceHash < right.sourceHash
        : left.sourcePath < right.sourcePath
    }
    sourceHashes = self.sourceFiles.map(\.sourceHash)
    self.declarations = declarations
  }
}

/// A user-defined type the prover must know about. Structs have one constructor described by
/// `fields`; enums have one constructor per entry in `enumCases`.
public struct VerificationDatatype: Codable, Equatable, Sendable {
  public let symbolID: String
  public let qualifiedName: String
  public let fields: [VerificationParameter]
  public let enumCases: [VerificationEnumCase]
  /// The lowered integer type backing a raw-value enum. Nil for every other datatype.
  public let rawType: VerificationType?
  public let span: SourceSpan

  public init(
    symbolID: String,
    qualifiedName: String,
    fields: [VerificationParameter],
    enumCases: [VerificationEnumCase] = [],
    rawType: VerificationType? = nil,
    span: SourceSpan
  ) {
    self.symbolID = symbolID
    self.qualifiedName = qualifiedName
    self.fields = fields
    self.enumCases = enumCases
    self.rawType = rawType
    self.span = span
  }
}

/// A raw-value enum's backing value, as the Typed IR carries it.
public enum VerificationRawValue: Codable, Equatable, Sendable {
  case integer(Int64)
  case text(String)
}

/// One enum constructor and the positional fields it carries in Dafny.
public struct VerificationEnumCase: Codable, Equatable, Sendable {
  public let qualifiedName: String
  public let parameters: [VerificationParameter]
  public let rawValue: VerificationRawValue?
  public let span: SourceSpan

  public init(
    qualifiedName: String,
    parameters: [VerificationParameter],
    rawValue: VerificationRawValue? = nil,
    span: SourceSpan
  ) {
    self.qualifiedName = qualifiedName
    self.parameters = parameters
    self.rawValue = rawValue
    self.span = span
  }
}

/// One proof obligation: a callable, the contract it claims, and the body that must satisfy
/// it. `sourcePath` and `sourceHash` travel with it so a generated proof can be shown stale
/// without re-reading the Swift source.
public struct VerificationFunction: Codable, Equatable, Sendable {
  public let symbolID: String
  public let qualifiedName: String
  public let genericParameters: [String]
  public let parameters: [VerificationParameter]
  public let returnType: VerificationType
  public let returnIntegerType: IntegerVerificationType?
  public let contract: VerificationContract
  public let body: [VerificationStatement]
  /// Whether `//@ pure` requires a statement-shaped implementation to retain function form.
  public let forcePure: Bool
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
    genericParameters: [String] = [],
    parameters: [VerificationParameter],
    returnType: VerificationType,
    returnIntegerType: IntegerVerificationType? = nil,
    contract: VerificationContract,
    body: [VerificationStatement],
    forcePure: Bool = false,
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
    self.genericParameters = genericParameters
    self.parameters = parameters
    self.returnType = returnType
    self.returnIntegerType = returnIntegerType
    self.contract = contract
    self.body = body
    self.forcePure = forcePure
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
  public let integerType: IntegerVerificationType?
  public let span: SourceSpan

  public init(
    name: String,
    type: VerificationType,
    integerType: IntegerVerificationType? = nil,
    span: SourceSpan
  ) {
    self.name = name
    self.type = type
    self.integerType = integerType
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
    integerType: IntegerVerificationType?,
    isMutable: Bool,
    initializer: VerificationExpression,
    span: SourceSpan
  )
  case assignment(name: String, value: VerificationExpression, span: SourceSpan)
  /// A bounds-checked replacement in one mutable local sequence.
  case sequenceAssignment(
    name: String,
    index: VerificationExpression,
    value: VerificationExpression,
    span: SourceSpan
  )
  /// A checked extension of one mutable local sequence by one element.
  case sequenceAppend(name: String, value: VerificationExpression, span: SourceSpan)
  /// `Set.insert(_:)` on a mutable local set, value-semantic like `sequenceAppend`.
  case setInsert(name: String, value: VerificationExpression, span: SourceSpan)
  /// `Set.remove(_:)` on a mutable local set, result discarded.
  case setRemove(name: String, value: VerificationExpression, span: SourceSpan)
  /// `dictionary[key] = value`; a nil value is Swift's key removal.
  case dictionaryAssignment(
    name: String, key: VerificationExpression, value: VerificationExpression?, span: SourceSpan)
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
