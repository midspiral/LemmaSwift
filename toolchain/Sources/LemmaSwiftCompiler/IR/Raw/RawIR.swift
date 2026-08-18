public enum RawDeclarationKind: String, Codable, Equatable, Sendable {
  case structure
  case `class`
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

public enum RawSelection: String, Codable, Equatable, Sendable {
  case unannotated
  case contractOnly
  case selected
  case external
}

public enum RawTypeKind: String, Codable, Equatable, Sendable {
  case named
  case optional
  case array
  case dictionary
  case tuple
  case function
  case unsupported
}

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

public enum RawThrowsKind: String, Codable, Equatable, Sendable {
  case none
  case untyped
  case typed
}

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

public struct RawNominalSignature: Codable, Equatable, Sendable {
  public let inheritedTypes: [RawTypeReference]
  public let genericParameters: [String]

  public init(inheritedTypes: [RawTypeReference], genericParameters: [String] = []) {
    self.inheritedTypes = inheritedTypes
    self.genericParameters = genericParameters
  }
}

public struct RawSyntaxToken: Codable, Equatable, Sendable {
  public let kind: String
  public let text: String
  public let isMissing: Bool

  public init(kind: String, text: String, isMissing: Bool) {
    self.kind = kind
    self.text = text
    self.isMissing = isMissing
  }
}

public struct RawSyntaxNode: Codable, Equatable, Sendable {
  public let kind: String
  public let token: RawSyntaxToken?
  public let children: [RawSyntaxNode]
  public let span: SourceSpan

  public init(kind: String, token: RawSyntaxToken?, children: [RawSyntaxNode], span: SourceSpan) {
    self.kind = kind
    self.token = token
    self.children = children
    self.span = span
  }
}

public struct RawUnsupportedSyntax: Codable, Equatable, Sendable {
  public let kind: String
  public let reason: String
  public let span: SourceSpan

  public init(kind: String, reason: String, span: SourceSpan) {
    self.kind = kind
    self.reason = reason
    self.span = span
  }
}

public enum RawBodyStatus: String, Codable, Equatable, Sendable {
  case absent
  case syntaxPreserved
}

public struct RawBody: Codable, Equatable, Sendable {
  public let status: RawBodyStatus
  public let syntax: RawSyntaxNode?
  public let unsupportedSyntax: [RawUnsupportedSyntax]

  public init(
    status: RawBodyStatus,
    syntax: RawSyntaxNode?,
    unsupportedSyntax: [RawUnsupportedSyntax] = []
  ) {
    self.status = status
    self.syntax = syntax
    self.unsupportedSyntax = unsupportedSyntax
  }
}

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
  public let annotations: [RawAnnotation]
  public let selection: RawSelection
  public let body: RawBody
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
    annotations: [RawAnnotation] = [],
    selection: RawSelection = .unannotated,
    body: RawBody = RawBody(status: .absent, syntax: nil),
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
    self.annotations = annotations
    self.selection = selection
    self.body = body
    self.eligibilityIssues = eligibilityIssues
    self.span = span
  }
}

public struct RawImport: Codable, Equatable, Sendable {
  public let path: String
  public let span: SourceSpan

  public init(path: String, span: SourceSpan) {
    self.path = path
    self.span = span
  }
}

public struct RawSourceFile: Codable, Equatable, Sendable {
  public static let schemaVersion = 1

  public let schemaVersion: Int
  public let generatorVersion: String
  public let specificationLanguageVersion: String
  public let moduleName: String?
  public let sourcePath: String
  public let sourceHash: String
  public let imports: [RawImport]
  public let declarations: [RawDeclaration]
  public let diagnostics: [CompilerDiagnostic]

  public init(
    generatorVersion: String,
    specificationLanguageVersion: String,
    moduleName: String?,
    sourcePath: String,
    sourceHash: String,
    imports: [RawImport],
    declarations: [RawDeclaration],
    diagnostics: [CompilerDiagnostic]
  ) {
    schemaVersion = Self.schemaVersion
    self.generatorVersion = generatorVersion
    self.specificationLanguageVersion = specificationLanguageVersion
    self.moduleName = moduleName
    self.sourcePath = sourcePath
    self.sourceHash = sourceHash
    self.imports = imports
    self.declarations = declarations
    self.diagnostics = diagnostics
  }

  public var hasErrors: Bool {
    diagnostics.contains { $0.severity == .error }
  }
}

public struct RawExtractionBundle: Codable, Equatable, Sendable {
  public let schemaVersion: Int
  public let files: [RawSourceFile]

  public init(files: [RawSourceFile]) {
    schemaVersion = RawSourceFile.schemaVersion
    self.files = files
  }
}

public struct DeclarationContractInfo: Codable, Equatable, Sendable {
  public let symbolID: String
  public let kind: RawDeclarationKind
  public let qualifiedName: String
  public let callableSignature: RawCallableSignature?
  public let selection: RawSelection
  public let contracts: [String]
  public let requires: [String]
  public let ensures: [String]
  public let eligibilityIssues: [RawEligibilityIssue]
  public let span: SourceSpan

  public init(declaration: RawDeclaration) {
    symbolID = declaration.symbolID
    kind = declaration.kind
    qualifiedName = declaration.qualifiedName
    callableSignature = declaration.callableSignature
    selection = declaration.selection
    contracts = declaration.annotations.filter { $0.kind == .contract }.compactMap(\.argument)
    requires = declaration.annotations.filter { $0.kind == .requires }.compactMap(\.argument)
    ensures = declaration.annotations.filter { $0.kind == .ensures }.compactMap(\.argument)
    eligibilityIssues = declaration.eligibilityIssues
    span = declaration.span
  }
}

public struct SourceContractInfo: Codable, Equatable, Sendable {
  public let sourcePath: String
  public let sourceHash: String
  public let declarations: [DeclarationContractInfo]
  public let diagnostics: [CompilerDiagnostic]

  public init(file: RawSourceFile) {
    sourcePath = file.sourcePath
    sourceHash = file.sourceHash
    declarations = file.declarations
      .filter { !$0.annotations.isEmpty }
      .map(DeclarationContractInfo.init)
    diagnostics = file.diagnostics
  }
}

public struct ContractInfoBundle: Codable, Equatable, Sendable {
  public let schemaVersion: Int
  public let files: [SourceContractInfo]

  public init(rawBundle: RawExtractionBundle) {
    schemaVersion = rawBundle.schemaVersion
    files = rawBundle.files
      .map(SourceContractInfo.init)
      .filter { !$0.declarations.isEmpty || !$0.diagnostics.isEmpty }
  }
}
