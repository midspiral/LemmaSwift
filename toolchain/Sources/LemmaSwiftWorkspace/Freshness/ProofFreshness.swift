// Recomputes every hash represented in proof-manifest.json without running a
// prover. A caller can gate `dafny verify` on `isFresh` and then separately
// inspect the captured verifier/audit output. Runs after generation and before
// the runner: cheap enough to put in front of every verification.

import Foundation

/// Why one source is not up to date. The order these are appended is part of the
/// encoded report, so the checker must keep raising them in a fixed sequence.
public enum ProofFreshnessIssue: String, Codable, Equatable, Sendable {
  case missingManifestEntry
  case staleIntegerModel
  case staleSourceHash
  case staleContractHash
  case staleDependencyHash
  case staleToolVersion
  case staleDafnyVersion
  case missingGeneratedArtifact
  case staleGeneratedArtifact
  case missingManualProof
  case staleManualProof
  case staleManifestEntry
  case additionsOnlyViolation
}

/// One source's verdict. An empty `issues` list is the only way to be fresh, so a
/// new kind of staleness is added as a case above rather than as a separate flag.
public struct ProofFreshness: Codable, Equatable, Sendable {
  public let moduleName: String
  public let sourcePath: String
  public let issues: [ProofFreshnessIssue]

  public init(moduleName: String, sourcePath: String, issues: [ProofFreshnessIssue]) {
    self.moduleName = moduleName
    self.sourcePath = sourcePath
    self.issues = issues
  }

  public var isFresh: Bool { issues.isEmpty }
}

/// A workspace is fresh only when every discovered source is fresh *and* the
/// manifest describes nothing else — an orphaned row means proofs exist for code
/// that no longer asks for them.
public struct ProofFreshnessReport: Codable, Equatable, Sendable {
  public let results: [ProofFreshness]
  public let staleManifestEntries: [ProofManifestEntry]

  public init(results: [ProofFreshness], staleManifestEntries: [ProofManifestEntry] = []) {
    self.results = results
    self.staleManifestEntries = staleManifestEntries
  }

  public var isFresh: Bool { results.allSatisfy(\.isFresh) && staleManifestEntries.isEmpty }
  public var staleEntries: [ProofFreshness] { results.filter { !$0.isFresh } }
}

public struct ProofWorkspaceFreshnessChecker: Sendable {
  public let configuration: LemmaSwiftConfiguration
  public let options: ProofGenerationOptions

  public init(
    configuration: LemmaSwiftConfiguration,
    options: ProofGenerationOptions = ProofGenerationOptions()
  ) {
    self.configuration = configuration
    self.options = options
  }

  /// Throws only when the manifest itself cannot be read or a proof file cannot be
  /// re-read; everything else a workspace does wrong comes back as an issue.
  public func check() throws -> ProofFreshnessReport {
    let manifestURL = ProofTreeLayout(configuration: configuration)
      .manifestURL(override: options.manifestRelativePath)
    let manifest = try ProofManifest.load(from: manifestURL)
    let discovered = try FreshnessSourceScanner(configuration: configuration).scan()
    return ProofFreshnessReport(
      results: try results(for: discovered, against: manifest),
      staleManifestEntries: staleManifestEntries(in: manifest, notIn: discovered)
    )
  }

  private func results(
    for discovered: [FreshnessSourceRecord],
    against manifest: ProofManifest
  ) throws -> [ProofFreshness] {
    let ordered = discovered.sorted { lhs, rhs in
      if lhs.moduleName != rhs.moduleName { return lhs.moduleName < rhs.moduleName }
      return lhs.sourcePath < rhs.sourcePath
    }
    return try ordered.map { try freshness(for: $0, against: manifest) }
  }

  private func freshness(
    for source: FreshnessSourceRecord,
    against manifest: ProofManifest
  ) throws -> ProofFreshness {
    guard let entry = manifest.entry(moduleName: source.moduleName, sourcePath: source.sourcePath)
    else {
      return ProofFreshness(
        moduleName: source.moduleName,
        sourcePath: source.sourcePath,
        issues: [.missingManifestEntry]
      )
    }
    var issues = versionIssues(in: manifest)
    if entry.integerModel != source.integerModel { issues.append(.staleIntegerModel) }
    issues += hashIssues(for: source, against: entry)
    issues += try artifactIssues(for: entry)
    return ProofFreshness(
      moduleName: source.moduleName,
      sourcePath: source.sourcePath,
      issues: issues
    )
  }

  /// A different tool or prover version invalidates every proof in the workspace,
  /// so this is reported per source rather than once for the run.
  private func versionIssues(in manifest: ProofManifest) -> [ProofFreshnessIssue] {
    var issues: [ProofFreshnessIssue] = []
    if manifest.toolVersion != options.toolVersion { issues.append(.staleToolVersion) }
    if manifest.dafnyVersion != options.dafnyVersion { issues.append(.staleDafnyVersion) }
    return issues
  }

  private func hashIssues(
    for source: FreshnessSourceRecord,
    against entry: ProofManifestEntry
  ) -> [ProofFreshnessIssue] {
    var issues: [ProofFreshnessIssue] = []
    if entry.sourceHash != source.sourceHash { issues.append(.staleSourceHash) }
    if entry.contractHash != source.contractHash { issues.append(.staleContractHash) }
    if entry.dependencyHash != source.dependencyHash { issues.append(.staleDependencyHash) }
    return issues
  }

  /// Stops at the first missing file: without the generated artifact there is
  /// nothing to compare a proof against, and without a proof there is nothing to
  /// validate.
  private func artifactIssues(for entry: ProofManifestEntry) throws -> [ProofFreshnessIssue] {
    let generatedURL = configuration.baseDirectory.appendingPathComponent(entry.generatedPath)
    let proofURL = configuration.baseDirectory.appendingPathComponent(entry.proofPath)
    guard FileManager.default.fileExists(atPath: generatedURL.path) else {
      return [.missingGeneratedArtifact]
    }
    var issues: [ProofFreshnessIssue] = []
    if (try? ProofHashing.file(generatedURL)) != entry.generatedHash {
      issues.append(.staleGeneratedArtifact)
    }
    guard FileManager.default.fileExists(atPath: proofURL.path) else {
      issues.append(.missingManualProof)
      return issues
    }
    issues += try manualProofIssues(at: proofURL, over: generatedURL, against: entry)
    return issues
  }

  /// Both files are re-read here rather than hashed in place: the additions-only
  /// check needs their text, and a proof that cannot be read is a thrown error
  /// rather than a staleness verdict.
  private func manualProofIssues(
    at proofURL: URL,
    over generatedURL: URL,
    against entry: ProofManifestEntry
  ) throws -> [ProofFreshnessIssue] {
    var issues: [ProofFreshnessIssue] = []
    let proofText = try String(contentsOf: proofURL, encoding: .utf8)
    if entry.proofHash != ProofHashing.text(proofText) { issues.append(.staleManualProof) }
    let generatedText = try String(contentsOf: generatedURL, encoding: .utf8)
    if !ProofAdditionsOnly.validate(generated: generatedText, proof: proofText).isValid {
      issues.append(.additionsOnlyViolation)
    }
    return issues
  }

  private func staleManifestEntries(
    in manifest: ProofManifest,
    notIn discovered: [FreshnessSourceRecord]
  ) -> [ProofManifestEntry] {
    let discoveredKeys = Set(discovered.map { "\($0.moduleName)\u{1f}\($0.sourcePath)" })
    return manifest.entries.filter { entry in
      !discoveredKeys.contains("\(entry.moduleName)\u{1f}\(entry.sourcePath)")
    }
  }
}

public extension ProofWorkspaceGenerator {
  func freshness() throws -> ProofFreshnessReport {
    try ProofWorkspaceFreshnessChecker(configuration: configuration, options: options).check()
  }
}
