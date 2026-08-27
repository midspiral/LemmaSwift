// The seam between the compiler and the proof workspace: the render stage of the
// pipeline. The workspace decides which sources need proofs and where the files
// go; a renderer decides what Dafny text one source becomes. The real Dafny
// emitter plugs in here — everything else in this target is renderer-agnostic.

import Foundation
import LemmaSwiftCompiler

/// Legacy source-at-a-time renderer retained as a small adapter for workspace unit tests.
/// Product generation uses `DafnyModuleArtifactRenderer` below.
public protocol DafnyArtifactRenderer: Sendable {
  func render(_ unit: DafnyProofSourceUnit) throws -> String
}

/// Implementations receive every source in one configured Swift module and must settle the
/// complete program before returning source-owned fragments. This is the Phase 3 compiler seam.
public protocol DafnyModuleArtifactRenderer: Sendable {
  func render(_ unit: DafnyProofModuleUnit) throws -> RenderedDafnyModule
}

/// One Swift source offered for rendering, with the hashes that decide whether its artifacts are
/// stale. `dependencyHash` remains only for the legacy source renderer; module-wide generation
/// replaces it with the backend-resolved transitive dependency hash.
public struct DafnyProofSourceUnit: Sendable {
  public let moduleName: String
  public let integerModel: VerificationIntegerModel
  public let textProfile: VerificationTextProfile
  public let sourceURL: URL
  public let relativeSourcePath: String
  public let sourceText: String
  public let sourceHash: String
  public let contractHash: String
  public let dependencyHash: String

  public init(
    moduleName: String,
    integerModel: VerificationIntegerModel = .mathematical,
    textProfile: VerificationTextProfile = .current,
    sourceURL: URL,
    relativeSourcePath: String,
    sourceText: String,
    sourceHash: String,
    contractHash: String,
    dependencyHash: String? = nil
  ) {
    self.moduleName = moduleName
    self.integerModel = integerModel
    self.textProfile = textProfile
    self.sourceURL = sourceURL
    self.relativeSourcePath = relativeSourcePath
    self.sourceText = sourceText
    self.sourceHash = sourceHash
    self.contractHash = contractHash
    self.dependencyHash = dependencyHash ?? sourceHash
  }
}

/// Every source under one configured module root, in deterministic relative-path order.
public struct DafnyProofModuleUnit: Sendable {
  public let moduleName: String
  public let integerModel: VerificationIntegerModel
  public let textProfile: VerificationTextProfile
  public let sources: [DafnyProofSourceUnit]

  public init(
    moduleName: String,
    integerModel: VerificationIntegerModel,
    textProfile: VerificationTextProfile = .current,
    sources: [DafnyProofSourceUnit]
  ) {
    self.moduleName = moduleName
    self.integerModel = integerModel
    self.textProfile = textProfile
    self.sources = sources.sorted { $0.relativeSourcePath < $1.relativeSourcePath }
  }
}

public enum RenderedDafnyDependencyKind: String, Codable, Equatable, Sendable {
  case datatype
  case verifiedCallable
  case trustedCallable
}

/// A backend-resolved dependency. The workspace combines this identity with the current source
/// and contract hashes; it does not infer graph edges from text.
public struct RenderedDafnyDependency: Codable, Equatable, Hashable, Sendable {
  public let symbolID: String
  public let relativeSourcePath: String
  public let kind: RenderedDafnyDependencyKind

  public init(
    symbolID: String,
    relativeSourcePath: String,
    kind: RenderedDafnyDependencyKind
  ) {
    self.symbolID = symbolID
    self.relativeSourcePath = relativeSourcePath
    self.kind = kind
  }
}

/// One contributing Swift source after module-wide emission has assigned declaration ownership.
public struct RenderedDafnySource: Equatable, Sendable {
  public let relativeSourcePath: String
  public let declarationSymbolIDs: [String]
  public let dependencies: [RenderedDafnyDependency]
  public let text: String

  public init(
    relativeSourcePath: String,
    declarationSymbolIDs: [String],
    dependencies: [RenderedDafnyDependency],
    text: String
  ) {
    self.relativeSourcePath = relativeSourcePath
    self.declarationSymbolIDs = declarationSymbolIDs
    self.dependencies = dependencies
    self.text = text
  }
}

/// The exact generated contents of one configured module. Shared support is not paired with a
/// manual proof and is included exactly once by that module's explicit project configuration.
public struct RenderedDafnyModule: Equatable, Sendable {
  public let moduleName: String
  public let textProfile: VerificationTextProfile
  public let supportText: String
  public let sources: [RenderedDafnySource]

  public init(
    moduleName: String,
    textProfile: VerificationTextProfile = .current,
    supportText: String,
    sources: [RenderedDafnySource]
  ) {
    self.moduleName = moduleName
    self.textProfile = textProfile
    self.supportText = supportText
    self.sources = sources.sorted { $0.relativeSourcePath < $1.relativeSourcePath }
  }
}

/// The default renderer. It fails closed until Verification IR can be emitted as
/// Dafny, so a workspace never records a manifest entry for text nobody produced.
public struct VerificationIRDafnyRenderer: DafnyArtifactRenderer {
  public init() {}

  public func render(_ unit: DafnyProofSourceUnit) throws -> String {
    throw ProofGenerationError.compilerIRIntegrationRequired(
      requirement: .verificationIRToDafny,
      source: unit.relativeSourcePath
    )
  }
}

/// Renders from a closure. Exists so tests and experiments can drive the whole
/// generation pipeline without the compiler back end.
public struct ClosureDafnyArtifactRenderer: DafnyArtifactRenderer {
  private let body: @Sendable (DafnyProofSourceUnit) throws -> String

  public init(_ body: @escaping @Sendable (DafnyProofSourceUnit) throws -> String) {
    self.body = body
  }

  public func render(_ unit: DafnyProofSourceUnit) throws -> String { try body(unit) }
}

/// Module-plan closure used by tests and by the CLI adapter that owns frontend and backend
/// dependencies unavailable to this workspace target.
public struct ClosureDafnyModuleArtifactRenderer: DafnyModuleArtifactRenderer {
  private let body: @Sendable (DafnyProofModuleUnit) throws -> RenderedDafnyModule

  public init(
    _ body: @escaping @Sendable (DafnyProofModuleUnit) throws -> RenderedDafnyModule
  ) {
    self.body = body
  }

  public func render(_ unit: DafnyProofModuleUnit) throws -> RenderedDafnyModule {
    try body(unit)
  }
}

/// Keeps the old test renderer usable while the production path remains strictly module-wide.
struct SourceRendererModuleAdapter: DafnyModuleArtifactRenderer {
  let renderer: any DafnyArtifactRenderer

  func render(_ unit: DafnyProofModuleUnit) throws -> RenderedDafnyModule {
    RenderedDafnyModule(
      moduleName: unit.moduleName,
      textProfile: unit.textProfile,
      supportText: "// Generated support for \(unit.moduleName).\n",
      sources: try unit.sources.map {
        RenderedDafnySource(
          relativeSourcePath: $0.relativeSourcePath,
          declarationSymbolIDs: ["\(unit.moduleName)::\($0.relativeSourcePath)"],
          dependencies: [
            RenderedDafnyDependency(
              symbolID: "\(unit.moduleName)::\($0.relativeSourcePath)",
              relativeSourcePath: $0.relativeSourcePath,
              kind: .verifiedCallable
            )
          ],
          text: try renderer.render($0)
        )
      }
    )
  }
}

/// Names the compiler stage a renderer still needs, so the failure says which
/// integration is missing rather than just "unimplemented".
public enum DafnyIntegrationRequirement: String, Codable, Equatable, Sendable {
  case typedIRToVerificationIR
  case verificationIRToDafny
}
