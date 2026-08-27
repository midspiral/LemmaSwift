// Recomputes every hash represented in proof-manifest.json without invoking the compiler or the
// prover. Backend-resolved dependency identities are persisted in the manifest, so this stage can
// update their source/contract hashes without guessing graph edges from generated Dafny text.

import Foundation
import LemmaSwiftCompiler

public enum ProofFreshnessIssue: String, Codable, Equatable, Sendable {
  case staleIntegerModel
  case staleTextProfile
  case staleSourceHash
  case staleContractHash
  case staleDependencyHash
  case staleToolVersion
  case staleDafnyVersion
  case missingGeneratedArtifact
  case staleGeneratedArtifact
  case missingManualProof
  case staleManualProof
  case additionsOnlyViolation
}

public enum ProofModuleFreshnessIssue: String, Codable, Equatable, Sendable {
  case missingManifestModule
  case staleIntegerModel
  case staleTextProfile
  case staleCompilationInputs
  case staleToolVersion
  case staleDafnyVersion
  case missingSupportArtifact
  case staleSupportArtifact
  case missingConfig
  case staleConfig
}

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

public struct ProofModuleFreshness: Codable, Equatable, Sendable {
  public let moduleName: String
  public let issues: [ProofModuleFreshnessIssue]

  public init(moduleName: String, issues: [ProofModuleFreshnessIssue]) {
    self.moduleName = moduleName
    self.issues = issues
  }

  public var isFresh: Bool { issues.isEmpty }
}

public struct ProofFreshnessReport: Codable, Equatable, Sendable {
  public let results: [ProofFreshness]
  public let moduleResults: [ProofModuleFreshness]
  public let staleManifestEntries: [ProofManifestEntry]
  public let staleManifestModules: [ProofManifestModule]

  public init(
    results: [ProofFreshness],
    moduleResults: [ProofModuleFreshness] = [],
    staleManifestEntries: [ProofManifestEntry] = [],
    staleManifestModules: [ProofManifestModule] = []
  ) {
    self.results = results
    self.moduleResults = moduleResults
    self.staleManifestEntries = staleManifestEntries
    self.staleManifestModules = staleManifestModules
  }

  public var isFresh: Bool {
    results.allSatisfy(\.isFresh)
      && moduleResults.allSatisfy(\.isFresh)
      && staleManifestEntries.isEmpty
      && staleManifestModules.isEmpty
  }

  public var staleEntries: [ProofFreshness] { results.filter { !$0.isFresh } }
  public var staleModules: [ProofModuleFreshness] { moduleResults.filter { !$0.isFresh } }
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

  public func check() throws -> ProofFreshnessReport {
    let manifestURL = ProofTreeLayout(configuration: configuration)
      .manifestURL(override: options.manifestRelativePath)
    let manifest = try ProofManifest.load(from: manifestURL)
    try ProofManifestStore().validateUnique(manifest.entries)
    try ProofManifestStore().validateUnique(manifest.modules)

    let discovered = try FreshnessSourceScanner(configuration: configuration).scan()
    let sourceMap = Dictionary(
      uniqueKeysWithValues: discovered.map {
        (sourceKey(module: $0.moduleName, sourcePath: $0.sourcePath), $0)
      }
    )
    let relativeMap = Dictionary(
      uniqueKeysWithValues: discovered.map {
        (sourceKey(module: $0.moduleName, sourcePath: $0.relativeSourcePath), $0)
      }
    )

    return ProofFreshnessReport(
      results: try sourceResults(
        sourceMap: sourceMap,
        relativeMap: relativeMap,
        manifest: manifest
      ),
      moduleResults: try moduleResults(discovered: discovered, manifest: manifest),
      staleManifestEntries: manifest.entries.filter {
        sourceMap[sourceKey(module: $0.moduleName, sourcePath: $0.sourcePath)] == nil
      },
      staleManifestModules: staleManifestModules(in: manifest)
    )
  }

  private func sourceResults(
    sourceMap: [String: FreshnessSourceRecord],
    relativeMap: [String: FreshnessSourceRecord],
    manifest: ProofManifest
  ) throws -> [ProofFreshness] {
    var results: [ProofFreshness] = []

    for entry in manifest.entries {
      guard
        let source = sourceMap[sourceKey(module: entry.moduleName, sourcePath: entry.sourcePath)]
      else { continue }
      results.append(
        try freshness(
          for: source,
          entry: entry,
          relativeMap: relativeMap,
          manifest: manifest
        )
      )
    }

    return results.sorted {
      if $0.moduleName != $1.moduleName { return $0.moduleName < $1.moduleName }
      return $0.sourcePath < $1.sourcePath
    }
  }

  private func freshness(
    for source: FreshnessSourceRecord,
    entry: ProofManifestEntry,
    relativeMap: [String: FreshnessSourceRecord],
    manifest: ProofManifest
  ) throws -> ProofFreshness {
    var issues = versionIssues(in: manifest)
    if entry.integerModel != source.integerModel { issues.append(.staleIntegerModel) }
    if entry.textProfile != source.textProfile { issues.append(.staleTextProfile) }
    if entry.sourceHash != source.sourceHash { issues.append(.staleSourceHash) }
    if entry.contractHash != source.contractHash { issues.append(.staleContractHash) }
    let currentDependencyHash = dependencyHash(
      entry.dependencies,
      moduleName: entry.moduleName,
      integerModel: source.integerModel,
      textProfile: source.textProfile,
      relativeMap: relativeMap
    )
    if entry.dependencyHash != currentDependencyHash { issues.append(.staleDependencyHash) }
    issues += try artifactIssues(for: entry)
    return ProofFreshness(
      moduleName: source.moduleName,
      sourcePath: source.sourcePath,
      issues: issues
    )
  }

  private func versionIssues(in manifest: ProofManifest) -> [ProofFreshnessIssue] {
    var issues: [ProofFreshnessIssue] = []
    if manifest.toolVersion != options.toolVersion { issues.append(.staleToolVersion) }
    if manifest.dafnyVersion != options.dafnyVersion { issues.append(.staleDafnyVersion) }
    return issues
  }

  private func dependencyHash(
    _ dependencies: [RenderedDafnyDependency],
    moduleName: String,
    integerModel: VerificationIntegerModel,
    textProfile: VerificationTextProfile,
    relativeMap: [String: FreshnessSourceRecord]
  ) -> String {
    var lines = [
      "integerModel=\(integerModel.rawValue)",
      "textProfile=\(textProfile.rawValue)",
    ]
    for dependency in dependencies.sorted(by: dependencyOrder) {
      let source = relativeMap[
        sourceKey(module: moduleName, sourcePath: dependency.relativeSourcePath)
      ]
      lines.append(
        [
          dependency.symbolID,
          dependency.kind.rawValue,
          dependency.relativeSourcePath,
          source?.sourceHash ?? "<missing>",
          source?.contractHash ?? "<missing>",
        ].joined(separator: "\u{1f}")
      )
    }
    return ProofHashing.text(lines.joined(separator: "\n"))
  }

  private func dependencyOrder(
    _ lhs: RenderedDafnyDependency,
    _ rhs: RenderedDafnyDependency
  ) -> Bool {
    if lhs.relativeSourcePath != rhs.relativeSourcePath {
      return lhs.relativeSourcePath < rhs.relativeSourcePath
    }
    if lhs.symbolID != rhs.symbolID { return lhs.symbolID < rhs.symbolID }
    return lhs.kind.rawValue < rhs.kind.rawValue
  }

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

  private func moduleResults(
    discovered: [FreshnessSourceRecord],
    manifest: ProofManifest
  ) throws -> [ProofModuleFreshness] {
    try configuration.modules.map { configured in
      guard let stored = manifest.module(named: configured.name) else {
        return ProofModuleFreshness(
          moduleName: configured.name,
          issues: [.missingManifestModule]
        )
      }
      var issues: [ProofModuleFreshnessIssue] = []
      if stored.integerModel != configured.integerModel { issues.append(.staleIntegerModel) }
      if stored.textProfile != configured.textProfile { issues.append(.staleTextProfile) }
      if manifest.toolVersion != options.toolVersion { issues.append(.staleToolVersion) }
      if manifest.dafnyVersion != options.dafnyVersion { issues.append(.staleDafnyVersion) }

      let currentInputs = discovered.filter { $0.moduleName == configured.name }.map {
        ProofManifestSourceInput(
          relativeSourcePath: $0.relativeSourcePath,
          sourcePath: $0.sourcePath,
          sourceHash: $0.sourceHash,
          contractHash: $0.contractHash
        )
      }.sorted { $0.relativeSourcePath < $1.relativeSourcePath }
      if stored.sourceInputs != currentInputs
        || !projectOwnershipMatches(stored, configured: configured, manifest: manifest)
      {
        issues.append(.staleCompilationInputs)
      }

      issues += generatedModuleArtifactIssues(
        path: stored.supportPath,
        expectedHash: stored.supportHash,
        missing: .missingSupportArtifact,
        stale: .staleSupportArtifact
      )
      issues += generatedModuleArtifactIssues(
        path: stored.configPath,
        expectedHash: stored.configHash,
        missing: .missingConfig,
        stale: .staleConfig
      )
      let currentConfigHash = try expectedDfyConfigHash(
        module: configured,
        projectInputs: stored.projectInputs,
        dafnyVersion: options.dafnyVersion
      )
      if currentConfigHash != stored.configHash,
        !issues.contains(.missingConfig), !issues.contains(.staleConfig)
      {
        issues.append(.staleConfig)
      }
      return ProofModuleFreshness(moduleName: configured.name, issues: issues)
    }.sorted { $0.moduleName < $1.moduleName }
  }

  private func generatedModuleArtifactIssues(
    path: String,
    expectedHash: String,
    missing: ProofModuleFreshnessIssue,
    stale: ProofModuleFreshnessIssue
  ) -> [ProofModuleFreshnessIssue] {
    let url = configuration.baseDirectory.appendingPathComponent(path)
    guard FileManager.default.fileExists(atPath: url.path) else { return [missing] }
    return (try? ProofHashing.file(url)) == expectedHash ? [] : [stale]
  }

  /// The explicit project must be exactly the module support plus the proof artifact owned by
  /// every source manifest row. This catches a missing/corrupt row without re-selecting roots by
  /// scanning Swift text; an actual source edit is already caught by the complete input hashes.
  private func projectOwnershipMatches(
    _ stored: ProofManifestModule,
    configured: ModuleConfiguration,
    manifest: ProofManifest
  ) -> Bool {
    let proofRoot = configuration.absoluteURL(for: configured.proofRoot).standardizedFileURL
    guard let support = projectPath(stored.supportPath, under: proofRoot) else { return false }
    var expected = [support]
    for entry in manifest.entries where entry.moduleName == configured.name {
      guard let proof = projectPath(entry.proofPath, under: proofRoot) else { return false }
      expected.append(proof)
    }
    return stored.projectInputs == expected.sorted()
  }

  private func projectPath(_ manifestPath: String, under proofRoot: URL) -> String? {
    let url = configuration.baseDirectory.appendingPathComponent(manifestPath).standardizedFileURL
    let prefix = proofRoot.path + "/"
    guard url.path.hasPrefix(prefix) else { return nil }
    return String(url.path.dropFirst(prefix.count))
  }

  private func staleManifestModules(in manifest: ProofManifest) -> [ProofManifestModule] {
    let configuredNames = Set(configuration.modules.map(\.name))
    return manifest.modules.filter { !configuredNames.contains($0.moduleName) }
  }

  private func sourceKey(module: String, sourcePath: String) -> String {
    "\(module)\u{1f}\(sourcePath)"
  }
}

extension ProofWorkspaceGenerator {
  public func freshness() throws -> ProofFreshnessReport {
    try ProofWorkspaceFreshnessChecker(configuration: configuration, options: options).check()
  }
}
