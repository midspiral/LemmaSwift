// The public face of proof generation, and the module-wide collect/plan/commit pipeline behind
// it. No output is written until every selected configured module has parsed, resolved, lowered,
// rendered, passed ownership checks, and satisfied the additions-only rule.

import Foundation

public struct ProofGenerationOptions: Equatable, Sendable {
  public let toolVersion: String
  public let dafnyVersion: String
  public let manifestRelativePath: String?
  public let configFileName: String
  /// A path selects its owning configured module. The complete module is still compiled and its
  /// complete Dafny project is verified; source-at-a-time semantic narrowing is unsound in Swift.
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
  public let moduleRenderer: any DafnyModuleArtifactRenderer
  public let options: ProofGenerationOptions

  public init(
    configuration: LemmaSwiftConfiguration,
    moduleRenderer: any DafnyModuleArtifactRenderer,
    options: ProofGenerationOptions = ProofGenerationOptions()
  ) {
    self.configuration = configuration
    self.moduleRenderer = moduleRenderer
    self.options = options
  }

  /// Compatibility seam for focused workspace tests. Product generation calls the module
  /// initializer above and cannot accidentally resolve files one at a time.
  public init(
    configuration: LemmaSwiftConfiguration,
    renderer: any DafnyArtifactRenderer,
    options: ProofGenerationOptions = ProofGenerationOptions()
  ) {
    self.init(
      configuration: configuration,
      moduleRenderer: SourceRendererModuleAdapter(renderer: renderer),
      options: options
    )
  }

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

  public func generate() throws -> ProofGenerationReport {
    try generate(regeneration: false, write: true)
  }

  public func regenerate() throws -> ProofGenerationReport {
    try generate(regeneration: true, write: true)
  }

  public func genCheck() throws -> ProofGenerationReport {
    try generate(regeneration: false, write: false)
  }

  public func generate(regeneration: Bool) throws -> ProofGenerationReport {
    try generate(regeneration: regeneration, write: true)
  }

  private func generate(regeneration: Bool, write: Bool) throws -> ProofGenerationReport {
    let workspaceRoot = configuration.baseDirectory.standardizedFileURL
    let layout = ProofTreeLayout(configuration: configuration)
    let manifestURL = layout.manifestURL(override: options.manifestRelativePath)
    let oldManifest = try loadExistingProofManifest(
      from: manifestURL,
      isPartial: !options.onlySourcePaths.isEmpty,
      isRegeneration: regeneration
    )
    try validatePartialVersion(oldManifest)

    let collected = try ProofModuleCollector(configuration: configuration).collect()
    let selected = try narrowed(collected)
    let planned = try plannedArtifacts(
      selected,
      regeneration: regeneration,
      workspaceRoot: workspaceRoot,
      layout: layout
    )
    try validateOutputOwnership(sourcePlans: planned.sources, modulePlans: planned.modules)

    let manifest = proofManifest(
      sourcePlans: planned.sources,
      modulePlans: planned.modules,
      oldManifest: oldManifest,
      selectedModuleNames: Set(selected.map { $0.module.name })
    )
    let committer = ProofWorkspaceCommitter(manifestURL: manifestURL, write: write)
    var changedPaths = planned.sources.flatMap(\.changedPaths)
    changedPaths += planned.modules.flatMap(\.changedPaths)
    changedPaths += try committer.commit(
      plans: planned.sources,
      modulePlans: planned.modules,
      manifest: manifest
    )

    return ProofGenerationReport(
      artifacts: planned.sources.map(\.artifact),
      staleManifestEntries: staleEntries(of: oldManifest, notIn: manifest.entries),
      manifestURL: manifestURL,
      configURLs: planned.modules.map(\.configURL).sorted { $0.path < $1.path },
      changedPaths: changedPaths
    )
  }

  private func plannedArtifacts(
    _ modules: [ProofModuleRecord],
    regeneration: Bool,
    workspaceRoot: URL,
    layout: ProofTreeLayout
  ) throws -> (sources: [PlannedProofArtifact], modules: [PlannedProofModuleArtifact]) {
    let planner = ProofArtifactPlanner(
      workspaceRoot: workspaceRoot,
      regeneration: regeneration
    )
    var sourcePlans: [PlannedProofArtifact] = []
    var modulePlans: [PlannedProofModuleArtifact] = []

    for record in modules {
      let rendered = try moduleRenderer.render(record.unit)
      try validate(rendered, against: record)

      for source in rendered.sources {
        guard let owner = record.sourcesByRelativePath[source.relativeSourcePath] else {
          throw ProofGenerationError.unsupportedConfiguration(
            "Dafny renderer assigned declarations to unknown source "
              + "'\(source.relativeSourcePath)' in module '\(record.module.name)'."
          )
        }
        sourcePlans.append(
          try planner.plan(
            for: owner,
            rendered: source,
            dependencyHash: try dependencyHash(
              source.dependencies,
              in: record
            )
          )
        )
      }

      modulePlans.append(
        try planModule(
          record,
          rendered: rendered,
          sourcePlans: Array(sourcePlans.suffix(rendered.sources.count)),
          workspaceRoot: workspaceRoot,
          layout: layout
        )
      )
    }

    return (
      sources: sourcePlans.sorted {
        if $0.manifestEntry.moduleName != $1.manifestEntry.moduleName {
          return $0.manifestEntry.moduleName < $1.manifestEntry.moduleName
        }
        return $0.manifestEntry.sourcePath < $1.manifestEntry.sourcePath
      },
      modules: modulePlans.sorted { $0.manifestModule.moduleName < $1.manifestModule.moduleName }
    )
  }

  private func validate(
    _ rendered: RenderedDafnyModule,
    against record: ProofModuleRecord
  ) throws {
    guard rendered.moduleName == record.module.name else {
      throw ProofGenerationError.unsupportedConfiguration(
        "Dafny renderer returned module '\(rendered.moduleName)' while rendering "
          + "'\(record.module.name)'."
      )
    }
    guard rendered.textProfile == record.module.textProfile else {
      throw ProofGenerationError.unsupportedConfiguration(
        "Dafny renderer returned text profile '\(rendered.textProfile.rawValue)' while rendering "
          + "'\(record.module.textProfile.rawValue)'."
      )
    }

    var sourcePaths = Set<String>()
    var ownedSymbols = Set<String>()
    for source in rendered.sources {
      guard sourcePaths.insert(source.relativeSourcePath).inserted else {
        throw ProofGenerationError.unsupportedConfiguration(
          "Dafny renderer returned source '\(source.relativeSourcePath)' more than once in "
            + "module '\(record.module.name)'."
        )
      }
      guard record.sourcesByRelativePath[source.relativeSourcePath] != nil else {
        throw ProofGenerationError.unsupportedConfiguration(
          "Dafny renderer returned source '\(source.relativeSourcePath)' outside module "
            + "'\(record.module.name)'."
        )
      }
      guard !source.declarationSymbolIDs.isEmpty else {
        throw ProofGenerationError.unsupportedConfiguration(
          "Dafny renderer returned an owner artifact with no declarations for "
            + "'\(source.relativeSourcePath)'."
        )
      }
      for symbolID in source.declarationSymbolIDs {
        guard ownedSymbols.insert(symbolID).inserted else {
          throw ProofGenerationError.unsupportedConfiguration(
            "Dafny declaration '\(symbolID)' has more than one owner in module "
              + "'\(record.module.name)'."
          )
        }
      }
      for dependency in source.dependencies {
        guard record.sourcesByRelativePath[dependency.relativeSourcePath] != nil else {
          throw ProofGenerationError.unsupportedConfiguration(
            "Dafny dependency '\(dependency.symbolID)' names unknown source "
              + "'\(dependency.relativeSourcePath)'."
          )
        }
      }
    }

    let referencedSymbols = Set(rendered.sources.flatMap(\.dependencies).map(\.symbolID))
    guard referencedSymbols.isSubset(of: ownedSymbols) else {
      let missing = referencedSymbols.subtracting(ownedSymbols).sorted().joined(separator: ", ")
      throw ProofGenerationError.unsupportedConfiguration(
        "Dafny dependencies have no declaration owner in module '\(record.module.name)': "
          + missing
      )
    }
  }

  private func dependencyHash(
    _ dependencies: [RenderedDafnyDependency],
    in record: ProofModuleRecord
  ) throws -> String {
    var lines = [
      "integerModel=\(record.module.integerModel.rawValue)",
      "textProfile=\(record.module.textProfile.rawValue)",
    ]
    for dependency in dependencies.sorted(by: dependencyOrder) {
      guard let source = record.sourcesByRelativePath[dependency.relativeSourcePath]?.unit else {
        throw ProofGenerationError.unsupportedConfiguration(
          "Cannot hash dependency '\(dependency.symbolID)' without source "
            + "'\(dependency.relativeSourcePath)'."
        )
      }
      lines.append(
        [
          dependency.symbolID,
          dependency.kind.rawValue,
          dependency.relativeSourcePath,
          source.sourceHash,
          source.contractHash,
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

  private func planModule(
    _ record: ProofModuleRecord,
    rendered: RenderedDafnyModule,
    sourcePlans: [PlannedProofArtifact],
    workspaceRoot: URL,
    layout: ProofTreeLayout
  ) throws -> PlannedProofModuleArtifact {
    let supportURL = layout.supportURL(for: record.module)
    let configURL = layout.configURL(for: record.module, named: options.configFileName)
    let supportText = try ProofGeneratedText.normalize(
      rendered.supportText,
      source: "\(record.module.name) shared support"
    )

    guard !sourcePlans.contains(where: { $0.proofURL.standardizedFileURL == supportURL }) else {
      throw ProofGenerationError.unsupportedConfiguration(
        "Module '\(record.module.name)' maps a source proof onto reserved support artifact "
          + "\(supportURL.path)."
      )
    }

    let proofInputs = try sourcePlans.map {
      try childPath($0.proofURL, relativeTo: record.proofRootURL)
    }
    let supportInput = try childPath(supportURL, relativeTo: record.proofRootURL)
    let projectInputs = Array(Set([supportInput] + proofInputs)).sorted()
    let configText = try DfyConfigGenerator.render(
      moduleName: record.module.name,
      includes: projectInputs,
      textProfile: record.module.textProfile,
      dafnyVersion: options.dafnyVersion
    )

    let sourceInputs = record.unit.sources.map {
      ProofManifestSourceInput(
        relativeSourcePath: $0.relativeSourcePath,
        sourcePath: proofRelativePath($0.sourceURL, to: workspaceRoot),
        sourceHash: $0.sourceHash,
        contractHash: $0.contractHash
      )
    }
    let manifestModule = ProofManifestModule(
      moduleName: record.module.name,
      integerModel: record.module.integerModel,
      textProfile: record.module.textProfile,
      supportPath: proofRelativePath(supportURL, to: workspaceRoot),
      supportHash: ProofHashing.text(supportText),
      configPath: proofRelativePath(configURL, to: workspaceRoot),
      configHash: ProofHashing.text(configText),
      projectInputs: projectInputs,
      sourceInputs: sourceInputs
    )
    var changedPaths: [String] = []
    if (try? String(contentsOf: supportURL, encoding: .utf8)) != supportText {
      changedPaths.append(supportURL.path)
    }
    if (try? String(contentsOf: configURL, encoding: .utf8)) != configText {
      changedPaths.append(configURL.path)
    }
    return PlannedProofModuleArtifact(
      supportURL: supportURL,
      supportText: supportText,
      configURL: configURL,
      configText: configText,
      manifestModule: manifestModule,
      changedPaths: changedPaths
    )
  }

  private func childPath(_ child: URL, relativeTo parent: URL) throws -> String {
    let childPath = child.standardizedFileURL.path
    let parentPath = parent.standardizedFileURL.path
    guard childPath.hasPrefix(parentPath + "/") else {
      throw ProofGenerationError.unsupportedConfiguration(
        "Dafny project input '\(childPath)' is outside configured proof root '\(parentPath)'."
      )
    }
    return String(childPath.dropFirst(parentPath.count + 1))
  }

  private func validateOutputOwnership(
    sourcePlans: [PlannedProofArtifact],
    modulePlans: [PlannedProofModuleArtifact]
  ) throws {
    var owners: [String: String] = [:]
    func claim(_ url: URL, owner: String) throws {
      let path = url.standardizedFileURL.path
      if let existing = owners[path] {
        throw ProofGenerationError.unsupportedConfiguration(
          "Proof output '\(path)' is owned by both \(existing) and \(owner)."
        )
      }
      owners[path] = owner
    }
    for plan in sourcePlans {
      try claim(plan.generatedURL, owner: "generated source \(plan.manifestEntry.sourcePath)")
      try claim(plan.proofURL, owner: "manual source \(plan.manifestEntry.sourcePath)")
    }
    for plan in modulePlans {
      try claim(plan.supportURL, owner: "module \(plan.manifestModule.moduleName) support")
      try claim(plan.configURL, owner: "module \(plan.manifestModule.moduleName) config")
    }
  }

  private func proofManifest(
    sourcePlans: [PlannedProofArtifact],
    modulePlans: [PlannedProofModuleArtifact],
    oldManifest: ProofManifest?,
    selectedModuleNames: Set<String>
  ) -> ProofManifest {
    var entries = sourcePlans.map(\.manifestEntry)
    var modules = modulePlans.map(\.manifestModule)
    if !options.onlySourcePaths.isEmpty, let oldManifest {
      entries += oldManifest.entries.filter { !selectedModuleNames.contains($0.moduleName) }
      modules += oldManifest.modules.filter { !selectedModuleNames.contains($0.moduleName) }
    }
    return ProofManifest(
      toolVersion: options.toolVersion,
      dafnyVersion: options.dafnyVersion,
      modules: modules,
      entries: entries
    )
  }

  /// Requested source paths select complete configured modules. A nonmatching path is an error,
  /// since silently compiling no module would make `check` claim success about nothing.
  private func narrowed(_ modules: [ProofModuleRecord]) throws -> [ProofModuleRecord] {
    guard !options.onlySourcePaths.isEmpty else { return modules }
    func contains(_ requested: String, in module: ProofModuleRecord) -> Bool {
      module.sourcesByRelativePath.values.contains { record in
        record.unit.relativeSourcePath == requested
          || record.paths.sourcePath == requested
          || record.paths.sourcePath.hasSuffix("/" + requested)
      }
    }
    let unmatched = options.onlySourcePaths.filter { requested in
      !modules.contains { contains(requested, in: $0) }
    }
    guard unmatched.isEmpty else {
      throw ProofGenerationError.unsupportedConfiguration(
        "No configured Swift module contains " + unmatched.sorted().joined(separator: ", ") + "."
      )
    }
    let selected = modules.filter { module in
      options.onlySourcePaths.contains { contains($0, in: module) }
    }
    return selected
  }

  private func validatePartialVersion(_ oldManifest: ProofManifest?) throws {
    guard !options.onlySourcePaths.isEmpty, let oldManifest else { return }
    let configuredProfiles = Dictionary(
      uniqueKeysWithValues: configuration.modules.map { ($0.name, $0.textProfile) }
    )
    let profilesMatch = oldManifest.modules.allSatisfy {
      configuredProfiles[$0.moduleName] == $0.textProfile
    }
    guard oldManifest.toolVersion == options.toolVersion,
      oldManifest.dafnyVersion == options.dafnyVersion,
      profilesMatch
    else {
      throw ProofGenerationError.unsupportedConfiguration(
        "A path-filtered generation cannot carry unselected modules across a tool, Dafny, or "
          + "text-profile change; run the complete workspace once."
      )
    }
  }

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
