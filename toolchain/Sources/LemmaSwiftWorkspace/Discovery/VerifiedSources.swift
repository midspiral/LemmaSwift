// Which Swift files ask to be verified. Two stages need that answer with
// different guarantees: generation needs them ordered, hashed and path-mapped
// before anything is rendered, while the freshness check only re-scans to see
// what exists today. They live together so the directive rule they must agree on
// is written once, in view of both.

import Foundation
import LemmaSwiftCompiler

/// One source that opted in, paired with the artifact paths it maps to.
struct ProofSourceRecord: Sendable {
  let unit: DafnyProofSourceUnit
  let paths: ProofArtifactPaths
}

/// Phase one of generation. Nothing is rendered or written here — the whole set is
/// collected and ordered first, so a run is reproducible and can still fail with
/// zero files touched.
struct ProofSourceCollector: Sendable {
  let configuration: LemmaSwiftConfiguration

  /// Modules are visited in name order and files in path order, and the result is
  /// re-sorted by module then source path, so the manifest never depends on the
  /// order the file system happened to enumerate.
  func collect() throws -> [ProofSourceRecord] {
    var records: [ProofSourceRecord] = []
    var claimedSourcePaths = Set<String>()

    for module in configuration.modules.sorted(by: { $0.name < $1.name }) {
      records += try verifiedRecords(in: module, claiming: &claimedSourcePaths)
    }
    return sortedByModuleThenSourcePath(records)
  }

  /// One module's opted-in sources, in path order. The claimed set is threaded
  /// through every module rather than reset per module, so a source two modules
  /// both cover fails the run instead of belonging to whichever came last.
  private func verifiedRecords(
    in module: ModuleConfiguration,
    claiming claimedSourcePaths: inout Set<String>
  ) throws -> [ProofSourceRecord] {
    let sourceRoot = try verifiedSourceRoot(for: module)
    var records: [ProofSourceRecord] = []
    for sourceURL in try swiftFiles(in: sourceRoot) {
      let source = try String(contentsOf: sourceURL, encoding: .utf8)
      guard declaresVerifyDirective(in: source) else { continue }
      let paths = try ProofPathMapper().paths(
        for: sourceURL,
        module: module,
        configuration: configuration
      )
      try claim(paths.sourcePath, of: sourceURL, in: &claimedSourcePaths)
      records.append(
        try record(for: sourceURL, text: source, module: module, under: sourceRoot, paths: paths)
      )
    }
    return records
  }

  private func verifiedSourceRoot(for module: ModuleConfiguration) throws -> URL {
    let sourceRoot = configuration.absoluteURL(for: module.sourceRoot).standardizedFileURL
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: sourceRoot.path, isDirectory: &isDirectory),
      isDirectory.boolValue
    else {
      throw WorkspaceError.pathDoesNotExist(sourceRoot.path)
    }
    return sourceRoot
  }

  private func swiftFiles(in root: URL) throws -> [URL] {
    guard let enumerator = FileManager.default.enumerator(
      at: root,
      includingPropertiesForKeys: [.isRegularFileKey],
      options: [.skipsHiddenFiles, .skipsPackageDescendants]
    ) else { throw WorkspaceError.unreadableSource(root.path) }
    return enumerator.compactMap { item in
      guard let url = item as? URL, url.pathExtension == "swift" else { return nil }
      return url.standardizedFileURL
    }.sorted { $0.path < $1.path }
  }

  /// Overlapping module source roots would give one source two proof homes, so the
  /// second claim is a configuration error rather than a silently dropped file.
  private func claim(
    _ sourcePath: String,
    of sourceURL: URL,
    in claimed: inout Set<String>
  ) throws {
    guard claimed.insert(sourcePath).inserted else {
      throw ProofGenerationError.unsupportedConfiguration(
        "A Swift source belongs to more than one configured module: \(sourceURL.path)"
      )
    }
  }

  private func record(
    for sourceURL: URL,
    text source: String,
    module: ModuleConfiguration,
    under sourceRoot: URL,
    paths: ProofArtifactPaths
  ) throws -> ProofSourceRecord {
    ProofSourceRecord(
      unit: DafnyProofSourceUnit(
        moduleName: module.name,
        integerModel: module.integerModel,
        sourceURL: sourceURL,
        relativeSourcePath: proofRelativePath(sourceURL, to: sourceRoot),
        sourceText: source,
        sourceHash: try ProofHashing.file(sourceURL),
        contractHash: ProofHashing.contractText(in: source)
      ),
      paths: paths
    )
  }

  private func sortedByModuleThenSourcePath(_ records: [ProofSourceRecord]) -> [ProofSourceRecord] {
    records.sorted {
      if $0.unit.moduleName != $1.unit.moduleName { return $0.unit.moduleName < $1.unit.moduleName }
      return $0.unit.relativeSourcePath < $1.unit.relativeSourcePath
    }
  }
}

/// What the freshness check needs to know about a source on disk: its identity in
/// the manifest and the three hashes a manifest row compares against.
struct FreshnessSourceRecord: Sendable {
  let moduleName: String
  let integerModel: VerificationIntegerModel
  let sourcePath: String
  let sourceHash: String
  let contractHash: String
  let dependencyHash: String
}

/// Finds the sources that ask to be verified today, independently of the manifest,
/// so a source added since the last run shows up as a missing entry. Deliberately
/// keeps raw enumeration order: the checker sorts its own results.
struct FreshnessSourceScanner: Sendable {
  let configuration: LemmaSwiftConfiguration

  func scan() throws -> [FreshnessSourceRecord] {
    var records: [FreshnessSourceRecord] = []
    for module in configuration.modules {
      let root = configuration.absoluteURL(for: module.sourceRoot).standardizedFileURL
      guard let enumerator = FileManager.default.enumerator(
        at: root,
        includingPropertiesForKeys: [.isRegularFileKey],
        options: [.skipsHiddenFiles, .skipsPackageDescendants]
      ) else { throw WorkspaceError.unreadableSource(root.path) }
      for case let sourceURL as URL in enumerator where sourceURL.pathExtension == "swift" {
        let source = try String(contentsOf: sourceURL, encoding: .utf8)
        guard declaresVerifyDirective(in: source) else { continue }
        records.append(try record(for: sourceURL, text: source, module: module))
      }
    }
    return records
  }

  private func record(
    for sourceURL: URL,
    text source: String,
    module: ModuleConfiguration
  ) throws -> FreshnessSourceRecord {
    // The mapping is discarded, but the call must stay: it throws when a source
    // sits outside its module, and the freshness check has to fail the same way
    // generation would rather than reporting a fresh workspace.
    _ = try ProofPathMapper().paths(for: sourceURL, module: module, configuration: configuration)
    let sourceHash = try ProofHashing.file(sourceURL)
    return FreshnessSourceRecord(
      moduleName: module.name,
      integerModel: module.integerModel,
      sourcePath: proofRelativePath(sourceURL, to: configuration.baseDirectory),
      sourceHash: sourceHash,
      contractHash: ProofHashing.contractText(in: source),
      dependencyHash: sourceHash
    )
  }
}

/// A source opts in with a `//@ verify` line. Bare `verify` and `verify <options>`
/// both count; nothing else does.
private func declaresVerifyDirective(in source: String) -> Bool {
  source.split(whereSeparator: \.isNewline).contains { rawLine in
    let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
    guard line.hasPrefix("//@") else { return false }
    let directive = line.dropFirst(3).trimmingCharacters(in: .whitespaces)
    return directive == "verify" || directive.hasPrefix("verify ")
  }
}
