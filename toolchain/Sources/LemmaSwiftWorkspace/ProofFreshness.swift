import Foundation

/// Recomputes every hash represented in proof-manifest.json without running a
/// prover. A caller can gate `dafny verify` on `isFresh` and then separately
/// inspect the captured verifier/audit output.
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
    let manifestURL = configuration.baseDirectory.appendingPathComponent(options.manifestRelativePath)
    let manifest = try ProofManifest.load(from: manifestURL)
    let discovered = try selectedSources()
    let discoveredKeys = Set(discovered.map { "\($0.moduleName)\u{1f}\($0.sourcePath)" })
    var results: [ProofFreshness] = []

    for source in discovered.sorted(by: { lhs, rhs in
      if lhs.moduleName != rhs.moduleName { return lhs.moduleName < rhs.moduleName }
      return lhs.sourcePath < rhs.sourcePath
    }) {
      var issues: [ProofFreshnessIssue] = []
      guard let entry = manifest.entry(moduleName: source.moduleName, sourcePath: source.sourcePath) else {
        results.append(ProofFreshness(moduleName: source.moduleName, sourcePath: source.sourcePath, issues: [.missingManifestEntry]))
        continue
      }
      if manifest.toolVersion != options.toolVersion { issues.append(.staleToolVersion) }
      if manifest.dafnyVersion != options.dafnyVersion { issues.append(.staleDafnyVersion) }
      if entry.sourceHash != source.sourceHash { issues.append(.staleSourceHash) }
      if entry.contractHash != source.contractHash { issues.append(.staleContractHash) }
      if entry.dependencyHash != source.dependencyHash { issues.append(.staleDependencyHash) }

      let generatedURL = configuration.baseDirectory.appendingPathComponent(entry.generatedPath)
      let proofURL = configuration.baseDirectory.appendingPathComponent(entry.proofPath)
      guard FileManager.default.fileExists(atPath: generatedURL.path) else {
        issues.append(.missingGeneratedArtifact)
        results.append(ProofFreshness(moduleName: source.moduleName, sourcePath: source.sourcePath, issues: issues))
        continue
      }
      if (try? ProofHashing.file(generatedURL)) != entry.generatedHash {
        issues.append(.staleGeneratedArtifact)
      }
      guard FileManager.default.fileExists(atPath: proofURL.path) else {
        issues.append(.missingManualProof)
        results.append(ProofFreshness(moduleName: source.moduleName, sourcePath: source.sourcePath, issues: issues))
        continue
      }
      let proofText = try String(contentsOf: proofURL, encoding: .utf8)
      if entry.proofHash != ProofHashing.text(proofText) { issues.append(.staleManualProof) }
      let generatedText = try String(contentsOf: generatedURL, encoding: .utf8)
      if !ProofAdditionsOnly.validate(generated: generatedText, proof: proofText).isValid {
        issues.append(.additionsOnlyViolation)
      }
      results.append(ProofFreshness(moduleName: source.moduleName, sourcePath: source.sourcePath, issues: issues))
    }

    let staleManifestEntries = manifest.entries.filter { entry in
      !discoveredKeys.contains("\(entry.moduleName)\u{1f}\(entry.sourcePath)")
    }
    return ProofFreshnessReport(results: results, staleManifestEntries: staleManifestEntries)
  }

  private struct SourceRecord {
    let moduleName: String
    let sourcePath: String
    let sourceHash: String
    let contractHash: String
    let dependencyHash: String
  }

  private func selectedSources() throws -> [SourceRecord] {
    var records: [SourceRecord] = []
    for module in configuration.modules {
      let root = configuration.absoluteURL(for: module.sourceRoot).standardizedFileURL
      guard let enumerator = FileManager.default.enumerator(
        at: root,
        includingPropertiesForKeys: [.isRegularFileKey],
        options: [.skipsHiddenFiles, .skipsPackageDescendants]
      ) else { throw WorkspaceError.unreadableSource(root.path) }
      for case let sourceURL as URL in enumerator where sourceURL.pathExtension == "swift" {
        let source = try String(contentsOf: sourceURL, encoding: .utf8)
        guard source.split(whereSeparator: \.isNewline).contains(where: { raw in
          let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
          guard line.hasPrefix("//@") else { return false }
          let directive = line.dropFirst(3).trimmingCharacters(in: .whitespaces)
          return directive == "verify" || directive.hasPrefix("verify ")
        }) else { continue }
        let paths = try ProofPathMapper().paths(for: sourceURL, module: module, configuration: configuration)
        let sourcePath = proofRelativePath(sourceURL, to: configuration.baseDirectory)
        let sourceHash = try ProofHashing.file(sourceURL)
        records.append(SourceRecord(
          moduleName: module.name,
          sourcePath: sourcePath,
          sourceHash: sourceHash,
          contractHash: ProofHashing.contractText(in: source),
          dependencyHash: sourceHash
        ))
        _ = paths
      }
    }
    return records
  }
}

public extension ProofWorkspaceGenerator {
  func freshness() throws -> ProofFreshnessReport {
    try ProofWorkspaceFreshnessChecker(configuration: configuration, options: options).check()
  }
}
