// How an extracted declaration records its signature: parameters, effects, and the
// unresolved Swift type spellings they are written in. Written by `extract`; `resolve`
// is what turns these spellings into `SemanticType`.

/// A callable's parameter list and result, still in source spelling.
public struct RawCallableSignature: Codable, Equatable, Sendable {
  public let parameters: [RawParameter]
  public let returnType: RawTypeReference
  public let effects: RawCallableEffects
  public let genericParameters: [String]

  public init(
    parameters: [RawParameter],
    returnType: RawTypeReference,
    effects: RawCallableEffects,
    genericParameters: [String] = []
  ) {
    self.parameters = parameters
    self.returnType = returnType
    self.effects = effects
    self.genericParameters = genericParameters
  }
}

/// The inheritance clause and generics of a type declaration.
public struct RawNominalSignature: Codable, Equatable, Sendable {
  public let inheritedTypes: [RawTypeReference]
  public let genericParameters: [String]

  public init(inheritedTypes: [RawTypeReference], genericParameters: [String] = []) {
    self.inheritedTypes = inheritedTypes
    self.genericParameters = genericParameters
  }
}

/// The effects that decide whether a callable is verifiable at all: LemmaSwift
/// currently refuses `async`, `throws`, and `inout`.
public struct RawCallableEffects: Codable, Equatable, Sendable {
  public let isStatic: Bool
  public let isMutating: Bool
  public let isAsync: Bool
  public let throwsKind: RawThrowsKind
  public let thrownType: RawTypeReference?

  public init(
    isStatic: Bool,
    isMutating: Bool,
    isAsync: Bool,
    throwsKind: RawThrowsKind,
    thrownType: RawTypeReference?
  ) {
    self.isStatic = isStatic
    self.isMutating = isMutating
    self.isAsync = isAsync
    self.throwsKind = throwsKind
    self.thrownType = thrownType
  }
}

/// Whether the callable throws, and whether it names a thrown type (Swift's typed
/// throws). Any kind other than `none` makes the callable ineligible for verification.
public enum RawThrowsKind: String, Codable, Equatable, Sendable {
  case none
  case untyped
  case typed
}

/// One parameter as written. `externalName` is nil when the parameter has no argument
/// label distinct from `localName`.
public struct RawParameter: Codable, Equatable, Sendable {
  public let externalName: String?
  public let localName: String
  public let type: RawTypeReference
  public let isInOut: Bool
  public let isVariadic: Bool
  public let hasDefaultValue: Bool
  public let span: SourceSpan

  public init(
    externalName: String?,
    localName: String,
    type: RawTypeReference,
    isInOut: Bool,
    isVariadic: Bool,
    hasDefaultValue: Bool,
    span: SourceSpan
  ) {
    self.externalName = externalName
    self.localName = localName
    self.type = type
    self.isInOut = isInOut
    self.isVariadic = isVariadic
    self.hasDefaultValue = hasDefaultValue
    self.span = span
  }
}

/// A structural spelling of a Swift type. `spelling` is the source text; `kind` and
/// `children` record only as much structure as the extractor could recognise without
/// a type checker, so `.unsupported` is a normal outcome rather than an error.
public struct RawTypeReference: Codable, Equatable, Sendable {
  public let kind: RawTypeKind
  public let spelling: String
  public let name: String?
  public let children: [RawTypeReference]

  public init(
    kind: RawTypeKind,
    spelling: String,
    name: String? = nil,
    children: [RawTypeReference] = []
  ) {
    self.kind = kind
    self.spelling = spelling
    self.name = name
    self.children = children
  }
}

public enum RawTypeKind: String, Codable, Equatable, Sendable {
  case named
  case optional
  case array
  case dictionary
  /// `Set<Element>`, recorded structurally with one child. Other generic-argument spellings
  /// stay `.named` and fail closed at resolution.
  case set
  case tuple
  case function
  case unsupported
}
