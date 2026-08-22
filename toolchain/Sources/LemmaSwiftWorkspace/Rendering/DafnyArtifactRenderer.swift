// The seam between the compiler and the proof workspace: the render stage of the
// pipeline. The workspace decides which sources need proofs and where the files
// go; a renderer decides what Dafny text one source becomes. The real Dafny
// emitter plugs in here — everything else in this target is renderer-agnostic.

import Foundation
import LemmaSwiftCompiler

/// Implementations must be deterministic: the same unit must render the same text
/// on every run, because the manifest records a hash of the result.
public protocol DafnyArtifactRenderer: Sendable {
  func render(_ unit: DafnyProofSourceUnit) throws -> String
}

/// One Swift source offered for rendering, with the hashes that decide whether its
/// artifacts are stale. `dependencyHash` defaults to `sourceHash` until dependency
/// tracking exists, so a unit is never left without one.
public struct DafnyProofSourceUnit: Sendable {
  public let moduleName: String
  public let integerModel: VerificationIntegerModel
  public let sourceURL: URL
  public let relativeSourcePath: String
  public let sourceText: String
  public let sourceHash: String
  public let contractHash: String
  public let dependencyHash: String

  public init(
    moduleName: String,
    integerModel: VerificationIntegerModel = .mathematical,
    sourceURL: URL,
    relativeSourcePath: String,
    sourceText: String,
    sourceHash: String,
    contractHash: String,
    dependencyHash: String? = nil
  ) {
    self.moduleName = moduleName
    self.integerModel = integerModel
    self.sourceURL = sourceURL
    self.relativeSourcePath = relativeSourcePath
    self.sourceText = sourceText
    self.sourceHash = sourceHash
    self.contractHash = contractHash
    self.dependencyHash = dependencyHash ?? sourceHash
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

/// Names the compiler stage a renderer still needs, so the failure says which
/// integration is missing rather than just "unimplemented".
public enum DafnyIntegrationRequirement: String, Codable, Equatable, Sendable {
  case typedIRToVerificationIR
  case verificationIRToDafny
}
