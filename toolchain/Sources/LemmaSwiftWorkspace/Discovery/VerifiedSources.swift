// Discovers configured Swift modules for proof generation. Compilation is module-wide: every
// Swift file is offered to the frontend exactly once, and the renderer decides which owner
// sources contribute declarations after parsing and semantic resolution.

import Foundation
import LemmaSwiftCompiler

/// One source in a configured module, paired with its deterministic proof paths.
struct ProofSourceRecord: Sendable {
  let unit: DafnyProofSourceUnit
  let paths: ProofArtifactPaths
}

/// The complete source set and path map for one configured Swift module.
struct ProofModuleRecord: Sendable {
  let module: ModuleConfiguration
  let unit: DafnyProofModuleUnit
  let sourcesByRelativePath: [String: ProofSourceRecord]
  let proofRootURL: URL
}

/// Phase one of generation. It performs no rendering and no writes. Modules and their files are
/// fully collected first so a later compiler error still leaves the workspace untouched.
struct ProofModuleCollector: Sendable {
  let configuration: LemmaSwiftConfiguration

  func collect() throws -> [ProofModuleRecord] {
    var result: [ProofModuleRecord] = []
    var claimedSourcePaths = Set<String>()

    for module in configuration.modules.sorted(by: { $0.name < $1.name }) {
      result.append(try record(for: module, claiming: &claimedSourcePaths))
    }
    return result
  }

  private func record(
    for module: ModuleConfiguration,
    claiming claimedSourcePaths: inout Set<String>
  ) throws -> ProofModuleRecord {
    let sourceRoot = configuration.absoluteURL(for: module.sourceRoot).standardizedFileURL
    var records: [ProofSourceRecord] = []

    for sourceURL in try ModuleSourceEnumerator(configuration: configuration)
      .swiftFiles(for: module)
    {
      let source = try String(contentsOf: sourceURL, encoding: .utf8)
      let paths = try ProofPathMapper().paths(
        for: sourceURL,
        module: module,
        configuration: configuration
      )
      try claim(sourceURL, in: &claimedSourcePaths)
      records.append(
        ProofSourceRecord(
          unit: DafnyProofSourceUnit(
            moduleName: module.name,
            integerModel: module.integerModel,
            textProfile: module.textProfile,
            sourceURL: sourceURL,
            relativeSourcePath: proofRelativePath(sourceURL, to: sourceRoot),
            sourceText: source,
            sourceHash: try ProofHashing.file(sourceURL),
            contractHash: ProofHashing.contractText(in: source)
          ),
          paths: paths
        )
      )
    }

    return ProofModuleRecord(
      module: module,
      unit: DafnyProofModuleUnit(
        moduleName: module.name,
        integerModel: module.integerModel,
            textProfile: module.textProfile,
        sources: records.map(\.unit)
      ),
      sourcesByRelativePath: Dictionary(
        uniqueKeysWithValues: records.map { ($0.unit.relativeSourcePath, $0) }
      ),
      proofRootURL: configuration.absoluteURL(for: module.proofRoot).standardizedFileURL
    )
  }

  /// Overlapping roots would compile the same source into two configured modules. That is an
  /// ownership error even if only one module currently selects a declaration in it.
  private func claim(_ sourceURL: URL, in claimed: inout Set<String>) throws {
    guard claimed.insert(sourceURL.standardizedFileURL.path).inserted else {
      throw ProofGenerationError.unsupportedConfiguration(
        "A Swift source belongs to more than one configured module: \(sourceURL.path)"
      )
    }
  }
}

/// The current hashes for a source on disk. Freshness selects rows from the manifest and uses
/// these records to recompute both direct and transitive dependency identities.
struct FreshnessSourceRecord: Sendable {
  let moduleName: String
  let integerModel: VerificationIntegerModel
  let textProfile: VerificationTextProfile
  let relativeSourcePath: String
  let sourcePath: String
  let sourceHash: String
  let contractHash: String
}

struct FreshnessSourceScanner: Sendable {
  let configuration: LemmaSwiftConfiguration

  func scan() throws -> [FreshnessSourceRecord] {
    var records: [FreshnessSourceRecord] = []
    for module in configuration.modules.sorted(by: { $0.name < $1.name }) {
      let root = configuration.absoluteURL(for: module.sourceRoot).standardizedFileURL
      for sourceURL in try ModuleSourceEnumerator(configuration: configuration)
        .swiftFiles(for: module)
      {
        let source = try String(contentsOf: sourceURL, encoding: .utf8)
        _ = try ProofPathMapper().paths(
          for: sourceURL,
          module: module,
          configuration: configuration
        )
        records.append(
          FreshnessSourceRecord(
            moduleName: module.name,
            integerModel: module.integerModel,
            textProfile: module.textProfile,
            relativeSourcePath: proofRelativePath(sourceURL, to: root),
            sourcePath: proofRelativePath(sourceURL, to: configuration.baseDirectory),
            sourceHash: try ProofHashing.file(sourceURL),
            contractHash: ProofHashing.contractText(in: source)
          )
        )
      }
    }
    return records.sorted {
      if $0.moduleName != $1.moduleName { return $0.moduleName < $1.moduleName }
      return $0.sourcePath < $1.sourcePath
    }
  }
}
