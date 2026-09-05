// The program shape `resolve` produces: a source-ordered module of typed datatypes and
// functions. `lower` walks the same declaration sequence into the backend IR.

/// A user-defined type as the resolver settled it. Structs have one constructor described by
/// `fields`; enums have one constructor per entry in `enumCases`.
public struct TypedDatatype: Codable, Equatable, Sendable {
  public let symbolID: String
  public let qualifiedName: String
  public let fields: [TypedParameter]
  public let enumCases: [TypedEnumCase]
  /// The integer type backing a raw-value enum. Nil for structs and payload enums.
  public let rawType: SemanticType?
  public let span: SourceSpan

  public init(
    symbolID: String,
    qualifiedName: String,
    fields: [TypedParameter],
    enumCases: [TypedEnumCase] = [],
    rawType: SemanticType? = nil,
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

/// A raw-value enum's backing value: the integer Swift assigned, or the String literal — for a
/// String enum, the case name when no literal is written.
public enum TypedRawValue: Codable, Equatable, Sendable {
  case integer(Int64)
  case text(String)
}

/// One Swift enum case after its associated values have been resolved positionally.
public struct TypedEnumCase: Codable, Equatable, Sendable {
  public let qualifiedName: String
  public let parameters: [TypedParameter]
  /// The fully resolved raw value, including values Swift synthesizes for omitted literals.
  public let rawValue: TypedRawValue?
  public let span: SourceSpan

  public init(
    qualifiedName: String,
    parameters: [TypedParameter],
    rawValue: TypedRawValue? = nil,
    span: SourceSpan
  ) {
    self.qualifiedName = qualifiedName
    self.parameters = parameters
    self.rawValue = rawValue
    self.span = span
  }
}

/// A declaration that survives semantic resolution. Keeping the two forms in one sequence is
/// what lets a datatype and a callable retain their relative position from the Swift source.
public enum TypedDeclaration: Codable, Equatable, Sendable {
  case datatype(TypedDatatype)
  case function(TypedFunction)
}

/// Every declaration one resolution run produced. Source files are sorted by path so a
/// multi-file module has a deterministic file order; declarations retain source order within it.
public struct TypedModule: Codable, Equatable, Sendable {
  public static let schemaVersion = 15

  public let schemaVersion: Int
  public let name: String
  public let sourceFiles: [TypedSourceFile]
  public let declarations: [TypedDeclaration]

  public var datatypes: [TypedDatatype] {
    declarations.compactMap { declaration in
      guard case .datatype(let datatype) = declaration else { return nil }
      return datatype
    }
  }

  public var functions: [TypedFunction] {
    declarations.compactMap { declaration in
      guard case .function(let function) = declaration else { return nil }
      return function
    }
  }

  public init(
    name: String,
    sourceFiles: [TypedSourceFile] = [],
    declarations: [TypedDeclaration] = []
  ) {
    schemaVersion = Self.schemaVersion
    self.name = name
    self.sourceFiles = sourceFiles.sorted { left, right in
      left.sourcePath == right.sourcePath
        ? left.sourceHash < right.sourceHash
        : left.sourcePath < right.sourcePath
    }
    self.declarations = declarations
  }
}

/// A function that will become a verification obligation, carrying the source path and
/// hash so a stale proof can be detected without re-reading the source.
public struct TypedFunction: Codable, Equatable, Sendable {
  public let symbolID: String
  public let qualifiedName: String
  /// Unconstrained Swift generic parameters, in declaration order.
  public let genericParameters: [String]
  public let parameters: [TypedParameter]
  public let returnType: SemanticType
  public let returnIntegerType: IntegerVerificationType?
  public let contract: TypedContract
  public let body: [TypedStatement]
  /// The source carried `//@ pure`. Syntactically expression-like bodies already become Dafny
  /// functions without it; this flag matters when a statement body needs `function by method`.
  public let forcePure: Bool
  /// Whether this callable is verified or merely trusted. A trusted callable has no body: its
  /// contract is taken as an axiom, so every caller must still discharge its preconditions while
  /// nothing ever checks that the implementation honours its postconditions.
  public let isTrusted: Bool
  /// Declared effects, kept so the backend can prove them discharged rather than assume them away.
  public let declaredThrows: Bool
  public let declaredAsync: Bool
  public let role: TypedCallableRole
  /// Hidden from the prover unless revealed, so a proof controls what it unfolds.
  public let isOpaque: Bool
  public let sourcePath: String
  public let sourceHash: String
  public let span: SourceSpan

  public init(
    symbolID: String,
    qualifiedName: String,
    genericParameters: [String] = [],
    parameters: [TypedParameter],
    returnType: SemanticType,
    returnIntegerType: IntegerVerificationType? = nil,
    contract: TypedContract,
    body: [TypedStatement],
    forcePure: Bool = false,
    isTrusted: Bool = false,
    declaredThrows: Bool = false,
    declaredAsync: Bool = false,
    role: TypedCallableRole = .verified,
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

/// A function's pre- and postconditions, already resolved to typed expressions.
public struct TypedContract: Codable, Equatable, Sendable {
  public let requires: [TypedExpression]
  public let ensures: [TypedExpression]
  public let decreases: TypedExpression?

  public init(
    requires: [TypedExpression],
    ensures: [TypedExpression],
    decreases: TypedExpression? = nil
  ) {
    self.requires = requires
    self.ensures = ensures
    self.decreases = decreases
  }
}

/// The statement forms a verifiable body may use. Loops are deliberately absent: the
/// resolver rejects them rather than representing them here.
/// What a callable is for. A lemma has no runtime meaning: it exists to be proved and invoked
/// from other proofs.
public enum TypedCallableRole: String, Codable, Equatable, Sendable {
  case verified
  case lemma
}

/// One arm of a match. An empty `constructorQualifiedNames` is the wildcard arm.
public struct TypedMatchArm: Codable, Equatable, Sendable {
  public let constructorQualifiedNames: [String]
  public let bindings: [TypedCaseBinding]
  public let body: [TypedStatement]
  public let span: SourceSpan

  public init(
    constructorQualifiedNames: [String],
    bindings: [TypedCaseBinding],
    body: [TypedStatement],
    span: SourceSpan
  ) {
    self.constructorQualifiedNames = constructorQualifiedNames
    self.bindings = bindings
    self.body = body
    self.span = span
  }
}

public struct TypedCaseBinding: Codable, Equatable, Sendable {
  public let name: String?
  public let fieldIndex: Int
  public let type: SemanticType

  public init(name: String?, fieldIndex: Int, type: SemanticType) {
    self.name = name
    self.fieldIndex = fieldIndex
    self.type = type
  }
}

/// What a `for` loop walks, once resolved.
public indirect enum TypedLoopHead: Codable, Equatable, Sendable {
  case range(lower: TypedExpression, upper: TypedExpression, isClosed: Bool)
  case elements(TypedExpression)
}

/// Case names are the on-disk spelling.
public enum TypedProofStep: String, Codable, Equatable, Sendable {
  case assert
  case assume
}

public indirect enum TypedStatement: Codable, Equatable, Sendable {
  case local(TypedLocalDeclaration)
  case assignment(name: String, value: TypedExpression, span: SourceSpan)
  /// Swift's value-semantic `array[index] = value`, restricted to a mutable local sequence.
  /// The index stays explicit so the backend can preserve Swift's out-of-bounds trap as a proof
  /// obligation before replacing the element in Dafny's immutable sequence value.
  case sequenceAssignment(
    name: String, index: TypedExpression, value: TypedExpression, span: SourceSpan)
  /// Swift's value-semantic `Array.append(_:)`, restricted to a mutable local sequence. Keeping
  /// it as a statement prevents a mutating operation from being mistaken for a pure call.
  case sequenceAppend(name: String, value: TypedExpression, span: SourceSpan)
  /// `Set.insert(_:)` on a mutable local set. Value-semantic like `append`; the discarded
  /// `(inserted, memberAfterInsert)` result is not modeled.
  case setInsert(name: String, value: TypedExpression, span: SourceSpan)
  /// `Set.remove(_:)` on a mutable local set, result discarded.
  case setRemove(name: String, value: TypedExpression, span: SourceSpan)
  /// `dictionary[key] = value` on a mutable local dictionary. A nil `value` is Swift's key
  /// removal, carried as nil rather than as a typed nil literal so backends need no guessing.
  case dictionaryAssignment(
    name: String, key: TypedExpression, value: TypedExpression?, span: SourceSpan)
  /// An `assert` or `assume` written above a statement. Both are proof steps rather than program
  /// steps: Swift runs neither. `assert` is a claim the prover must discharge; `assume` is an
  /// unproved assumption the author is taking on deliberately.
  case proofStep(TypedProofStep, TypedExpression, SourceSpan)
  /// A `for` loop. There is no decreases field: the measure is the range, and a `for` carrying an
  /// explicit one is refused at resolution rather than represented here.
  case forLoop(
    binder: String?,
    binderType: SemanticType,
    head: TypedLoopHead,
    invariants: [TypedExpression],
    body: [TypedStatement],
    span: SourceSpan
  )
  /// A `repeat` loop. The measure is required: the body runs before the condition is first read,
  /// so nothing about the guard bounds the iteration count.
  case repeatLoop(
    body: [TypedStatement],
    condition: TypedExpression,
    invariants: [TypedExpression],
    decreases: TypedExpression,
    span: SourceSpan
  )
  case match(subject: TypedExpression, arms: [TypedMatchArm], span: SourceSpan)
  case throwStatement(span: SourceSpan)
  case havoc(
    name: String, type: SemanticType, isDeclaration: Bool, isMutable: Bool, span: SourceSpan
  )
  case ghostBinding(
    name: String,
    type: SemanticType,
    isMutable: Bool,
    value: TypedExpression,
    span: SourceSpan
  )
  case ghostAssignment(name: String, value: TypedExpression, span: SourceSpan)
  case reveal(symbolID: String, span: SourceSpan)
  case lemmaCall(TypedCall, span: SourceSpan)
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
    case .assignment(_, _, let span), .sequenceAssignment(_, _, _, let span),
      .sequenceAppend(_, _, let span),
      .setInsert(_, _, let span), .setRemove(_, _, let span),
      .dictionaryAssignment(_, _, _, let span),
      .ifElse(_, _, _, let span), .return(_, let span),
      .whileLoop(_, _, _, _, let span), .proofStep(_, _, let span),
      .forLoop(_, _, _, _, _, let span), .repeatLoop(_, _, _, _, let span),
      .match(_, _, let span), .throwStatement(let span), .havoc(_, _, _, _, let span),
      .ghostBinding(_, _, _, _, let span), .ghostAssignment(_, _, let span),
      .reveal(_, let span), .lemmaCall(_, let span):
      span
    case .expression(let expression): expression.span
    }
  }
}

public struct TypedLocalDeclaration: Codable, Equatable, Sendable {
  public let name: String
  public let type: SemanticType
  public let integerType: IntegerVerificationType?
  public let isMutable: Bool
  public let initializer: TypedExpression
  public let span: SourceSpan

  public init(
    name: String,
    type: SemanticType,
    integerType: IntegerVerificationType? = nil,
    isMutable: Bool,
    initializer: TypedExpression,
    span: SourceSpan
  ) {
    self.name = name
    self.type = type
    self.integerType = integerType
    self.isMutable = isMutable
    self.initializer = initializer
    self.span = span
  }
}

public struct TypedParameter: Codable, Equatable, Sendable {
  public let externalName: String?
  public let localName: String
  public let type: SemanticType
  public let integerType: IntegerVerificationType?
  public let span: SourceSpan

  public init(
    externalName: String?,
    localName: String,
    type: SemanticType,
    integerType: IntegerVerificationType? = nil,
    span: SourceSpan
  ) {
    self.externalName = externalName
    self.localName = localName
    self.type = type
    self.integerType = integerType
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
