// A single Swift declaration exactly as the frontend extracted it, before any name or
// type resolution has happened. Produced by `extract`; `resolve` reads `selection` and
// `eligibilityIssues` to decide which declarations become verification obligations.

/// One extracted declaration. Every field is a faithful record of the source; nothing
/// here has been resolved, so a declaration can be well-formed and still unverifiable.
public struct RawDeclaration: Codable, Equatable, Sendable {
  public let symbolID: String
  public let kind: RawDeclarationKind
  public let name: String
  public let qualifiedName: String
  public let parentSymbolID: String?
  public let modifiers: [String]
  public let attributes: [String]
  public let callableSignature: RawCallableSignature?
  public let nominalSignature: RawNominalSignature?
  /// The expression after `=` on an enum case. A nil value means the case has no explicit raw
  /// value; whether Swift synthesizes one is decided from the enclosing enum's raw type during
  /// semantic resolution.
  public let enumRawValue: ParsedExpression?
  public let annotations: [RawAnnotation]
  public let selection: RawSelection
  public let body: RawBody
  public let initializerBodyShape: RawInitializerBodyShape?
  public let eligibilityIssues: [RawEligibilityIssue]
  public let span: SourceSpan

  public init(
    symbolID: String,
    kind: RawDeclarationKind,
    name: String,
    qualifiedName: String,
    parentSymbolID: String?,
    modifiers: [String] = [],
    attributes: [String] = [],
    callableSignature: RawCallableSignature? = nil,
    nominalSignature: RawNominalSignature? = nil,
    enumRawValue: ParsedExpression? = nil,
    annotations: [RawAnnotation] = [],
    selection: RawSelection = .unannotated,
    body: RawBody = RawBody(status: .absent, syntax: nil),
    initializerBodyShape: RawInitializerBodyShape? = nil,
    eligibilityIssues: [RawEligibilityIssue] = [],
    span: SourceSpan
  ) {
    self.symbolID = symbolID
    self.kind = kind
    self.name = name
    self.qualifiedName = qualifiedName
    self.parentSymbolID = parentSymbolID
    self.modifiers = modifiers
    self.attributes = attributes
    self.callableSignature = callableSignature
    self.nominalSignature = nominalSignature
    self.enumRawValue = enumRawValue
    self.annotations = annotations
    self.selection = selection
    self.body = body
    self.initializerBodyShape = initializerBodyShape
    self.eligibilityIssues = eligibilityIssues
    self.span = span
  }

  /// Conditional declarations remain in Raw as conservative name/overload/shape blockers, but
  /// syntax-only extraction cannot know which branch the Swift build selected.
  public var isConditionallyCompiled: Bool {
    eligibilityIssues.contains { $0.code == "eligibility.conditional-compilation" }
  }
}

/// The frontend's syntactic record of an initializer body, for the one question the resolver
/// asks about it: is this initializer nothing but memberwise assignment? The frontend records
/// what it can see without resolution; matching members against stored properties and sources
/// against parameters happens in the resolver, which owns both.
public struct RawInitializerBodyShape: Codable, Equatable, Sendable {
  /// Each `self.<member> = <source>` statement in the body, in source order, where `source` is
  /// a bare identifier. A statement of any other form is not recorded and instead clears
  /// `isPlainAssignmentSequence`.
  public let selfAssignments: [RawSelfAssignment]
  /// True only when the declaration could be memberwise construction: not failable, throwing,
  /// asynchronous, or generic, and its body consists solely of the recorded assignments.
  public let isPlainAssignmentSequence: Bool

  public init(selfAssignments: [RawSelfAssignment], isPlainAssignmentSequence: Bool) {
    self.selfAssignments = selfAssignments
    self.isPlainAssignmentSequence = isPlainAssignmentSequence
  }
}

/// One `self.<member> = <source>` statement inside an initializer body.
public struct RawSelfAssignment: Codable, Equatable, Sendable {
  public let member: String
  public let source: String

  public init(member: String, source: String) {
    self.member = member
    self.source = source
  }
}

/// The declaration forms the extractor recognises. Anything else is skipped entirely
/// rather than recorded as an unsupported declaration.
public enum RawDeclarationKind: String, Codable, Equatable, Sendable {
  case structure
  case `class`
  case actor
  case enumeration
  case `protocol`
  case `extension`
  case typeAlias
  case enumCase
  case freeFunction
  case staticMethod
  case instanceMethod
  case initializer
  case computedProperty
  case storedProperty
  case protocolRequirement
}

/// Why a declaration is in the bundle. `contractOnly` declarations contribute their
/// pre- and postconditions to callers without having their own body verified.
public enum RawSelection: String, Codable, Equatable, Sendable {
  case unannotated
  case contractOnly
  case selected
  case external
}

/// A reason this declaration cannot be verified, recorded at extraction time so the
/// frontend can fail closed with a precise message instead of deferring to `resolve`.
public struct RawEligibilityIssue: Codable, Equatable, Sendable {
  public let code: String
  public let message: String
  public let span: SourceSpan?

  public init(code: String, message: String, span: SourceSpan? = nil) {
    self.code = code
    self.message = message
    self.span = span
  }
}
