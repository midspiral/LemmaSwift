import Foundation
import LemmaSwiftCompiler

/// Input handed to the lowering/emission adapter.  This is deliberately
/// independent of the current compiler IR so a future TypedIR/VerificationIR
/// implementation can be plugged in without changing workspace semantics.
public struct DafnyProofSourceUnit: Sendable {
  public let moduleName: String
  public let sourceURL: URL
  public let relativeSourcePath: String
  public let sourceText: String
  public let sourceHash: String
  public let contractHash: String
  public let dependencyHash: String

  public init(
    moduleName: String,
    sourceURL: URL,
    relativeSourcePath: String,
    sourceText: String,
    sourceHash: String,
    contractHash: String,
    dependencyHash: String? = nil
  ) {
    self.moduleName = moduleName
    self.sourceURL = sourceURL
    self.relativeSourcePath = relativeSourcePath
    self.sourceText = sourceText
    self.sourceHash = sourceHash
    self.contractHash = contractHash
    self.dependencyHash = dependencyHash ?? sourceHash
  }
}

public protocol DafnyArtifactRenderer: Sendable {
  func render(_ unit: DafnyProofSourceUnit) throws -> String
}

/// Default adapter until the compiler's Verification IR lowering is wired in.
/// Failing explicitly is important: a comment-only or guessed Dafny artifact
/// would create a false verification claim.
public struct VerificationIRDafnyRenderer: DafnyArtifactRenderer {
  public init() {}

  public func render(_ unit: DafnyProofSourceUnit) throws -> String {
    throw ProofGenerationError.compilerIRIntegrationRequired(
      requirement: .verificationIRToDafny,
      source: unit.relativeSourcePath
    )
  }
}

/// Closure adapter useful for tests and for clients that already own a
/// Verification IR lowering pipeline.
public struct ClosureDafnyArtifactRenderer: DafnyArtifactRenderer {
  private let body: @Sendable (DafnyProofSourceUnit) throws -> String

  public init(_ body: @escaping @Sendable (DafnyProofSourceUnit) throws -> String) {
    self.body = body
  }

  public func render(_ unit: DafnyProofSourceUnit) throws -> String { try body(unit) }
}

public enum DafnyIntegrationRequirement: String, Codable, Equatable, Sendable {
  case typedIRToVerificationIR
  case verificationIRToDafny
}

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

public struct GeneratedProofArtifact: Codable, Equatable, Sendable {
  public let moduleName: String
  public let sourcePath: String
  public let generatedPath: String
  public let proofPath: String
  public let generatedHash: String
  public let proofHash: String?
  public let seededManualProof: Bool

  public init(
    moduleName: String,
    sourcePath: String,
    generatedPath: String,
    proofPath: String,
    generatedHash: String,
    proofHash: String?,
    seededManualProof: Bool
  ) {
    self.moduleName = moduleName
    self.sourcePath = sourcePath
    self.generatedPath = generatedPath
    self.proofPath = proofPath
    self.generatedHash = generatedHash
    self.proofHash = proofHash
    self.seededManualProof = seededManualProof
  }
}

public struct ProofGenerationReport: Codable, Equatable, Sendable {
  public let artifacts: [GeneratedProofArtifact]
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
    self.changedPaths = changedPaths.sorted()
  }
}

public struct ProofGenerationOptions: Equatable, Sendable {
  public let toolVersion: String
  public let dafnyVersion: String
  public let manifestRelativePath: String
  public let configFileName: String

  public init(
    toolVersion: String = ProofManifestConstants.defaultToolVersion,
    dafnyVersion: String = "4.11.0",
    manifestRelativePath: String = "Proofs/proof-manifest.json",
    configFileName: String = "dfyconfig.toml"
  ) {
    self.toolVersion = toolVersion
    self.dafnyVersion = dafnyVersion
    self.manifestRelativePath = manifestRelativePath
    self.configFileName = configFileName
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

  /// Performs the same deterministic render and byte comparisons as
  /// `generate`, but does not modify generated, manual, config, or manifest
  /// files. This is suitable for CI's gen-check command.
  public func genCheck() throws -> ProofGenerationReport {
    try generate(regeneration: false, write: false)
  }

  public func generate(regeneration: Bool) throws -> ProofGenerationReport {
    try generate(regeneration: regeneration, write: true)
  }

  private func generate(regeneration: Bool, write: Bool) throws -> ProofGenerationReport {
    let manager = FileManager.default
    let base = configuration.baseDirectory.standardizedFileURL
    var sourceRecords: [(unit: DafnyProofSourceUnit, paths: ProofArtifactPaths)] = []
    var seenSourcePaths = Set<String>()

    for module in configuration.modules.sorted(by: { $0.name < $1.name }) {
      let sourceRoot = configuration.absoluteURL(for: module.sourceRoot).standardizedFileURL
      var isDirectory: ObjCBool = false
      guard manager.fileExists(atPath: sourceRoot.path, isDirectory: &isDirectory), isDirectory.boolValue else {
        throw WorkspaceError.pathDoesNotExist(sourceRoot.path)
      }
      let files = try swiftFiles(in: sourceRoot)
      for sourceURL in files {
        let source = try String(contentsOf: sourceURL, encoding: .utf8)
        guard containsVerifyDirective(source) else { continue }
        let paths = try ProofPathMapper().paths(
          for: sourceURL,
          module: module,
          configuration: configuration
        )
        guard seenSourcePaths.insert(paths.sourcePath).inserted else {
          throw ProofGenerationError.unsupportedConfiguration(
            "A Swift source belongs to more than one configured module: \(sourceURL.path)"
          )
        }
        let relative = proofRelativePath(sourceURL, to: sourceRoot)
        sourceRecords.append((
          DafnyProofSourceUnit(
            moduleName: module.name,
            sourceURL: sourceURL,
            relativeSourcePath: relative,
            sourceText: source,
            sourceHash: try ProofHashing.file(sourceURL),
            contractHash: ProofHashing.contractText(in: source)
          ),
          paths
        ))
      }
    }
    sourceRecords.sort {
      if $0.unit.moduleName != $1.unit.moduleName { return $0.unit.moduleName < $1.unit.moduleName }
      return $0.unit.relativeSourcePath < $1.unit.relativeSourcePath
    }

    let manifestURL = base.appendingPathComponent(options.manifestRelativePath)
    let oldManifest = (try? ProofManifest.load(from: manifestURL))
    var artifacts: [GeneratedProofArtifact] = []
    var entries: [ProofManifestEntry] = []
    var changedPaths: [String] = []
    var pendingArtifactWrites: [(url: URL, data: Data)] = []
    // Emit a pinned config even when a module currently has no selected
    // verification roots; this keeps the proof workspace shape stable. The
    // conventional `Proofs/Core`, `Proofs/Other` layout receives one shared
    // `Proofs/dfyconfig.toml`, matching the documented workspace contract.
    let configURLs = Set(configurationProofConfigURLs())

    for record in sourceRecords {
      let unit = record.unit
      let paths = record.paths
      let generatedURL = URL(fileURLWithPath: paths.generatedPath)
      let proofURL = URL(fileURLWithPath: paths.proofPath)
      let oldGenerated = try? String(contentsOf: generatedURL, encoding: .utf8)
      let existingProof = try? String(contentsOf: proofURL, encoding: .utf8)
      let rendered = try normalizedGeneratedText(try renderer.render(unit), source: unit.relativeSourcePath)
      let generatedHash = ProofHashing.text(rendered)
      var proofText: String?
      var seeded = false

      if regeneration, let existingProof {
        guard let oldGenerated else {
          throw ProofGenerationError.missingOldGeneratedArtifact(generatedURL.path)
        }
        let merge = try ProofAdditionsOnly.merge(oldGenerated: oldGenerated, oldProof: existingProof, newGenerated: rendered)
        proofText = merge
      } else if let existingProof {
        if let oldGenerated {
          try validateAdditions(existingProof, over: oldGenerated, path: proofURL.path)
        } else {
          try validateAdditions(existingProof, over: rendered, path: proofURL.path)
        }
        proofText = existingProof
      } else {
        proofText = rendered
        seeded = true
      }

      if write {
        pendingArtifactWrites.append((generatedURL, Data(rendered.utf8)))
        if let proofText { pendingArtifactWrites.append((proofURL, Data(proofText.utf8))) }
      }
      let finalProofHash = proofText.map(ProofHashing.text)
      let sourceManifestPath = proofRelativePath(URL(fileURLWithPath: paths.sourcePath), to: base)
      let generatedManifestPath = proofRelativePath(generatedURL, to: base)
      let proofManifestPath = proofRelativePath(proofURL, to: base)
      entries.append(ProofManifestEntry(
        moduleName: unit.moduleName,
        sourcePath: sourceManifestPath,
        generatedPath: generatedManifestPath,
        proofPath: proofManifestPath,
        sourceHash: unit.sourceHash,
        contractHash: unit.contractHash,
        dependencyHash: unit.dependencyHash,
        generatedHash: generatedHash,
        proofHash: finalProofHash
      ))
      artifacts.append(GeneratedProofArtifact(
        moduleName: unit.moduleName,
        sourcePath: sourceManifestPath,
        generatedPath: generatedManifestPath,
        proofPath: proofManifestPath,
        generatedHash: generatedHash,
        proofHash: finalProofHash,
        seededManualProof: seeded
      ))
      let didGeneratedChange = oldGenerated != rendered
      let didProofChange = existingProof != proofText
      if didGeneratedChange { changedPaths.append(generatedURL.path) }
      if didProofChange { changedPaths.append(proofURL.path) }

    }

    let manifest = ProofManifest(toolVersion: options.toolVersion, dafnyVersion: options.dafnyVersion, entries: entries)
    let configContent = try DfyConfigGenerator.render(
      configuration: configuration,
      dafnyVersion: options.dafnyVersion
    )
    if write {
      // All source files and additions-only checks have completed before the
      // first write. This prevents an invalid manual proof in a later module
      // from leaving an earlier module half-regenerated.
      for pending in pendingArtifactWrites {
        try AtomicFileWriter.write(pending.data, to: pending.url)
      }
      let oldManifestData = try? Data(contentsOf: manifestURL)
      let newManifestData = try manifest.encoded()
      if oldManifestData != newManifestData { changedPaths.append(manifestURL.path) }
      try AtomicFileWriter.write(newManifestData, to: manifestURL)
    } else if let oldManifestData = try? Data(contentsOf: manifestURL), oldManifestData != (try? manifest.encoded()) {
      changedPaths.append(manifestURL.path)
    } else if !manager.fileExists(atPath: manifestURL.path) {
      changedPaths.append(manifestURL.path)
    }

    for configURL in configURLs.sorted(by: { $0.path < $1.path }) {
      if write {
        let oldData = try? Data(contentsOf: configURL)
        if oldData != Data(configContent.utf8) { changedPaths.append(configURL.path) }
        try AtomicFileWriter.write(Data(configContent.utf8), to: configURL)
      } else if (try? Data(contentsOf: configURL)) != Data(configContent.utf8) {
        changedPaths.append(configURL.path)
      }
    }

    let currentKeys = Set(entries.map { "\($0.moduleName)\u{1f}\($0.sourcePath)" })
    let stale = oldManifest?.entries.filter {
      !currentKeys.contains("\($0.moduleName)\u{1f}\($0.sourcePath)")
    } ?? []
    return ProofGenerationReport(
      artifacts: artifacts,
      staleManifestEntries: stale,
      manifestURL: manifestURL,
      configURLs: configURLs.sorted(by: { $0.path < $1.path }),
      changedPaths: changedPaths
    )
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

  private func configurationProofConfigURLs() -> [URL] {
    let proofRoots = configuration.modules.map {
      configuration.absoluteURL(for: $0.proofRoot).standardizedFileURL
    }
    let base = configuration.baseDirectory.standardizedFileURL
    let relativeComponents = proofRoots.map { root -> [String] in
      let path = root.path
      guard path.hasPrefix(base.path + "/") else { return [] }
      return String(path.dropFirst(base.path.count + 1)).split(separator: "/").map(String.init)
    }
    if !relativeComponents.isEmpty,
      relativeComponents.allSatisfy({ !$0.isEmpty && $0[0] == "Proofs" }) {
      return [base.appendingPathComponent("Proofs").appendingPathComponent(options.configFileName)]
    }
    return proofRoots.map { $0.appendingPathComponent(options.configFileName) }
  }

  private func containsVerifyDirective(_ source: String) -> Bool {
    source.split(whereSeparator: \.isNewline).contains { rawLine in
      let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
      guard line.hasPrefix("//@") else { return false }
      let directive = line.dropFirst(3).trimmingCharacters(in: .whitespaces)
      return directive == "verify" || directive.hasPrefix("verify ")
    }
  }

  private func normalizedGeneratedText(_ text: String, source: String) throws -> String {
    let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    guard !normalized.contains("\0") else {
      throw ProofGenerationError.invalidGeneratedText(source: source, reason: "NUL byte")
    }
    let body = normalized.hasSuffix("\n") ? String(normalized.dropLast()) : normalized
    return body + "\n"
  }

  private func validateAdditions(_ proof: String, over generated: String, path: String) throws {
    let validation = ProofAdditionsOnly.validate(generated: generated, proof: proof)
    guard validation.isValid else {
      throw ProofGenerationError.additionsOnlyViolation(path: path, issues: validation.issues)
    }
  }
}

public typealias ProofWorkspace = ProofWorkspaceGenerator

func proofRelativePath(_ url: URL, to base: URL) -> String {
  let source = url.standardizedFileURL.path
  let root = base.standardizedFileURL.path
  if source.hasPrefix(root + "/") { return String(source.dropFirst(root.count + 1)) }
  return url.lastPathComponent
}
