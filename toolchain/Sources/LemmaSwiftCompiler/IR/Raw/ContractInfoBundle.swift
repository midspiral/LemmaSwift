// A contract-only projection of a raw extraction bundle, for tools that want the
// annotations without the body syntax. Derived after `extract` and never fed back into
// `resolve`; files and declarations with nothing to report are dropped, not emptied.

/// The contract view of a whole extraction run.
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

/// The contract view of one source file. Only annotated declarations survive.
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

/// The contract view of one declaration, with its annotations split out by kind.
public struct DeclarationContractInfo: Codable, Equatable, Sendable {
  public let symbolID: String
  public let kind: RawDeclarationKind
  public let qualifiedName: String
  public let callableSignature: RawCallableSignature?
  public let selection: RawSelection
  public let contracts: [String]
  public let requires: [String]
  public let ensures: [String]
  public let decreases: String?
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
    decreases = declaration.annotations.first { $0.kind == .decreases }?.argument
    eligibilityIssues = declaration.eligibilityIssues
    span = declaration.span
  }
}
