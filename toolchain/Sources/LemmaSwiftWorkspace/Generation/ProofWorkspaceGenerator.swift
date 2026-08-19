// The public face of proof generation, and the three-phase pipeline behind it:
// collect every verified source, plan every artifact, then commit. The phases are
// ordered for safety, not style — nothing is written until every source has been
// planned and every additions-only check has passed.

import Foundation

/// The knobs a run records into its manifest. `toolVersion` and `dafnyVersion` are
/// part of freshness: changing either makes existing proofs stale on purpose.
public struct ProofGenerationOptions: Equatable, Sendable {
  public let toolVersion: String
  public let dafnyVersion: String
  /// Pins the manifest somewhere explicit; nil places it beside the generated config.
  public let manifestRelativePath: String?
  public let configFileName: String
  /// When non-empty, only these sources are rendered — matched against a source's path as the
  /// workspace records it, so a caller can pass what it read off the command line. Everything
  /// else in the workspace is left exactly as it was, including its manifest rows.
  public let onlySourcePaths: Set<String>

  public init(
    toolVersion: String = ProofManifestConstants.defaultToolVersion,
    dafnyVersion: String = "4.11.0",
    manifestRelativePath: String? = nil,
    configFileName: String = "dfyconfig.toml",
    onlySourcePaths: Set<String> = []
  ) {
    self.toolVersion = toolVersion
    self.dafnyVersion = dafnyVersion
    self.manifestRelativePath = manifestRelativePath
    self.configFileName = configFileName
    self.onlySourcePaths = onlySourcePaths
  }
}

public struct ProofWorkspaceGenerator: Sendable {
  public let configuration: LemmaSwiftConfiguration
  public let renderer: any DafnyArtifactRenderer
  public let options: ProofGenerationOptions

  public init(
    configuration: LemmaSwiftConfiguration,
    renderer: any DafnyArtifactRenderer,
    options: ProofGenerationOptions = ProofGenerationOptions()
  ) {
    self.configuration = configuration
    self.renderer = renderer
    self.options = options
  }

  /// Uses the default renderer, which fails until the Dafny emitter exists.
  public init(
    configuration: LemmaSwiftConfiguration,
    options: ProofGenerationOptions = ProofGenerationOptions()
  ) {
    self.init(
      configuration: configuration,
      renderer: VerificationIRDafnyRenderer(),
      options: options
    )
  }

  /// Writes artifacts, preserving any existing manual proof as the author left it.
  public func generate() throws -> ProofGenerationReport {
    try generate(regeneration: false, write: true)
  }

  /// Writes artifacts, carrying manual additions forward onto new generated text.
  public func regenerate() throws -> ProofGenerationReport {
    try generate(regeneration: true, write: true)
  }

  /// Reports what a `generate()` would change without touching the workspace.
  public func genCheck() throws -> ProofGenerationReport {
    try generate(regeneration: false, write: false)
  }

  /// The writing entry point with the merge behaviour chosen at the call site,
  /// for callers that carry `regeneration` as data rather than branching on it.
  public func generate(regeneration: Bool) throws -> ProofGenerationReport {
    try generate(regeneration: regeneration, write: true)
  }

  private func generate(regeneration: Bool, write: Bool) throws -> ProofGenerationReport {
    let base = configuration.baseDirectory.standardizedFileURL
    let manifestURL = ProofTreeLayout(configuration: configuration)
      .manifestURL(override: options.manifestRelativePath)
    // Read before anything is committed: the stale-entry report describes the
    // manifest this run replaces.
    let oldManifest = (try? ProofManifest.load(from: manifestURL))

    let plans = try plannedArtifacts(regeneration: regeneration, workspaceRoot: base)
    let manifest = proofManifest(for: plans)
    let configURLs = Set(proofConfigURLs()).sorted(by: { $0.path < $1.path })
    let changedPaths = try commitPlans(
      plans,
      manifest: manifest,
      manifestURL: manifestURL,
      configURLs: configURLs,
      write: write
    )

    return ProofGenerationReport(
      artifacts: plans.map(\.artifact),
      staleManifestEntries: staleEntries(of: oldManifest, notIn: manifest.entries),
      manifestURL: manifestURL,
      configURLs: configURLs,
      changedPaths: changedPaths
    )
  }

  /// Phases one and two together: collect every verified source, then decide the
  /// bytes of its artifacts. Neither phase writes, so a failure anywhere in here
  /// leaves the workspace exactly as it was found.
  private func plannedArtifacts(
    regeneration: Bool,
    workspaceRoot: URL
  ) throws -> [PlannedProofArtifact] {
    let collected = try ProofSourceCollector(configuration: configuration).collect()
    // Narrowing happens after collection, not during it, so a path that matches nothing is
    // reported as such rather than silently verifying an empty workspace.
    let records = try narrowed(collected)
    let planner = ProofArtifactPlanner(
      renderer: renderer,
      workspaceRoot: workspaceRoot,
      regeneration: regeneration
    )
    return try records.map { try planner.plan(for: $0) }
  }

  private func proofManifest(for plans: [PlannedProofArtifact]) -> ProofManifest {
    ProofManifest(
      toolVersion: options.toolVersion,
      dafnyVersion: options.dafnyVersion,
      entries: plans.map(\.manifestEntry)
    )
  }

  /// The records a run should render, given `onlySourcePaths`. A requested path that matches no
  /// verified source is an error: silently proving nothing would report success.
  private func narrowed(_ records: [ProofSourceRecord]) throws -> [ProofSourceRecord] {
    guard !options.onlySourcePaths.isEmpty else { return records }
    let selected = records.filter { record in
      options.onlySourcePaths.contains { requested in
        record.unit.relativeSourcePath == requested
          || record.paths.sourcePath == requested
          || record.paths.sourcePath.hasSuffix("/" + requested)
      }
    }
    guard !selected.isEmpty else {
      throw ProofGenerationError.unsupportedConfiguration(
        "No verified source matches "
          + options.onlySourcePaths.sorted().joined(separator: ", ")
          + ". A source must carry '//@ verify' to be verified."
      )
    }
    return selected
  }

  private func proofConfigURLs() -> [URL] {
    ProofTreeLayout(configuration: configuration).configURLs(named: options.configFileName)
  }

  /// Phase three. The config is rendered here, ahead of the committer, so an
  /// unsupported Dafny version aborts the run with zero files touched.
  private func commitPlans(
    _ plans: [PlannedProofArtifact],
    manifest: ProofManifest,
    manifestURL: URL,
    configURLs: [URL],
    write: Bool
  ) throws -> [String] {
    let configContent = try DfyConfigGenerator.render(
      configuration: configuration,
      dafnyVersion: options.dafnyVersion
    )
    let committer = ProofWorkspaceCommitter(
      manifestURL: manifestURL,
      configURLs: configURLs,
      write: write
    )
    var changedPaths = plans.flatMap(\.changedPaths)
    changedPaths += try committer.commit(
      plans: plans,
      manifest: manifest,
      configContent: configContent
    )
    return changedPaths
  }

  /// Rows of the previous manifest that this run no longer produces: their source
  /// was deleted, renamed, or stopped asking to be verified.
  private func staleEntries(
    of oldManifest: ProofManifest?,
    notIn entries: [ProofManifestEntry]
  ) -> [ProofManifestEntry] {
    let currentKeys = Set(entries.map { "\($0.moduleName)\u{1f}\($0.sourcePath)" })
    return oldManifest?.entries.filter {
      !currentKeys.contains("\($0.moduleName)\u{1f}\($0.sourcePath)")
    } ?? []
  }
}

public typealias ProofWorkspace = ProofWorkspaceGenerator
