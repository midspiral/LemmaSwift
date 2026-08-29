// What one generation run tells its caller: the artifact it produced per source,
// the files it changed, the manifest rows nothing maps to any more — and the ways
// a run can fail. The CLI prints from these types; nothing here touches disk.

import Foundation
import LemmaSwiftCompiler

public struct ProofGenerationReport: Codable, Equatable, Sendable {
  public let artifacts: [GeneratedProofArtifact]
  /// Manifest rows whose source no longer exists or no longer opts in.
  public let staleManifestEntries: [ProofManifestEntry]
  public let manifestURL: URL
  public let configURLs: [URL]
  public let changedPaths: [String]

  public init(
    artifacts: [GeneratedProofArtifact],
    staleManifestEntries: [ProofManifestEntry] = [],
    manifestURL: URL,
    configURLs: [URL] = [],
    changedPaths: [String] = []
  ) {
    self.artifacts = artifacts
    self.staleManifestEntries = staleManifestEntries
    self.manifestURL = manifestURL
    self.configURLs = configURLs
    // Sorted here so a report never leaks the order files happened to be visited.
    self.changedPaths = changedPaths.sorted()
  }
}

/// One source's outcome. `seededManualProof` is true only when this run created
/// the `.dfy` file, which is the caller's cue that a human has not reviewed it.
public struct GeneratedProofArtifact: Codable, Equatable, Sendable {
  public let moduleName: String
  public let integerModel: VerificationIntegerModel
  public let textProfile: VerificationTextProfile
  public let sourcePath: String
  public let generatedPath: String
  public let proofPath: String
  public let generatedHash: String
  public let proofHash: String?
  public let seededManualProof: Bool

  public init(
    moduleName: String,
    integerModel: VerificationIntegerModel = .mathematical,
    textProfile: VerificationTextProfile = .asciiNoCR,
    sourcePath: String,
    generatedPath: String,
    proofPath: String,
    generatedHash: String,
    proofHash: String?,
    seededManualProof: Bool
  ) {
    self.moduleName = moduleName
    self.integerModel = integerModel
    self.textProfile = textProfile
    self.sourcePath = sourcePath
    self.generatedPath = generatedPath
    self.proofPath = proofPath
    self.generatedHash = generatedHash
    self.proofHash = proofHash
    self.seededManualProof = seededManualProof
  }
}

/// Every failure aborts the run before anything is written, so each case describes
/// a workspace that was left exactly as it was found.
public enum ProofGenerationError: Error, Equatable, CustomStringConvertible {
  case compilerIRIntegrationRequired(requirement: DafnyIntegrationRequirement, source: String)
  case invalidGeneratedText(source: String, reason: String)
  case missingOldGeneratedArtifact(String)
  case additionsOnlyViolation(path: String, issues: [String])
  case unsupportedConfiguration(String)

  public var description: String {
    switch self {
    case .compilerIRIntegrationRequired(let requirement, let source):
      return "Dafny generation for '\(source)' requires \(requirement.rawValue) integration."
    case .invalidGeneratedText(let source, let reason):
      return "Invalid generated Dafny for '\(source)': \(reason)"
    case .missingOldGeneratedArtifact(let path):
      return "Cannot safely regenerate manual proof without the old generated artifact: \(path)"
    case .additionsOnlyViolation(let path, let issues):
      return "Manual proof is not additions-only at \(path): \(issues.joined(separator: "; "))."
    case .unsupportedConfiguration(let message): return message
    }
  }
}
