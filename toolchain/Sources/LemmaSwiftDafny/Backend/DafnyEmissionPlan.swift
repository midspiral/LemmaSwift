// One module-wide Dafny emission, partitioned only after names, declaration shapes,
// dependencies, and shared support have been settled globally.

import LemmaSwiftCompiler

/// Why a declaration participates in another source artifact's freshness identity.
public enum DafnyDependencyKind: String, Codable, Equatable, Sendable {
  case datatype
  case verifiedCallable
  case trustedCallable
}

/// A stable declaration identity in the module dependency graph. Hashes are deliberately
/// supplied by the workspace from current source bytes; the backend owns graph semantics,
/// while the workspace owns files and freshness.
public struct DafnyDeclarationDependency: Codable, Equatable, Hashable, Sendable {
  public let symbolID: String
  public let sourcePath: String
  public let kind: DafnyDependencyKind

  public init(symbolID: String, sourcePath: String, kind: DafnyDependencyKind) {
    self.symbolID = symbolID
    self.sourcePath = sourcePath
    self.kind = kind
  }
}

/// The generated declarations owned by one Swift source. `text` intentionally excludes shared
/// support, which has exactly one owner at the configured-module level.
public struct DafnySourceEmission: Equatable, Sendable {
  public let sourcePath: String
  public let sourceHash: String
  public let declarationSymbolIDs: [String]
  public let dependencies: [DafnyDeclarationDependency]
  public let text: String

  public init(
    sourcePath: String,
    sourceHash: String,
    declarationSymbolIDs: [String],
    dependencies: [DafnyDeclarationDependency],
    text: String
  ) {
    self.sourcePath = sourcePath
    self.sourceHash = sourceHash
    self.declarationSymbolIDs = declarationSymbolIDs
    self.dependencies = dependencies
    self.text = text
  }
}

/// The one-to-one mapping from a configured Swift module to a Dafny project: one generated-only
/// support artifact plus one source-owned artifact for every contributing Swift file.
public struct DafnyModuleEmissionPlan: Equatable, Sendable {
  public let moduleName: String
  public let integerModel: VerificationIntegerModel
  public let textProfile: VerificationTextProfile
  public let supportText: String
  public let sources: [DafnySourceEmission]

  public init(
    moduleName: String,
    integerModel: VerificationIntegerModel,
    textProfile: VerificationTextProfile,
    supportText: String,
    sources: [DafnySourceEmission]
  ) {
    self.moduleName = moduleName
    self.integerModel = integerModel
    self.textProfile = textProfile
    self.supportText = supportText
    self.sources = sources
  }
}
