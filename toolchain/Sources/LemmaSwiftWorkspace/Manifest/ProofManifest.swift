// The record of what was generated from what: one row per verified source, each
// carrying the hashes that let a later run decide whether anything moved. This is
// the workspace's memory between runs — the freshness check reads nothing else,
// and its JSON is committed, so the encoding must stay stable byte for byte.

import Foundation
import LemmaSwiftCompiler
import LemmaSwiftHashing

/// Values stamped into every manifest. `schemaVersion` moves only when the on-disk
/// shape changes; `defaultToolVersion` moves whenever a release should invalidate
/// the proofs the previous one generated.
public enum ProofManifestConstants {
  public static let schemaVersion = 4
  public static let defaultToolVersion = LemmaSwiftVersion.current
}

/// One Swift input to a module-wide compiler run. Every configured source is recorded, including
/// files that own no emitted declaration, because name lookup and diagnostics still see them.
public struct ProofManifestSourceInput: Codable, Equatable, Sendable {
  public let relativeSourcePath: String
  public let sourcePath: String
  public let sourceHash: String
  public let contractHash: String

  public init(
    relativeSourcePath: String,
    sourcePath: String,
    sourceHash: String,
    contractHash: String
  ) {
    self.relativeSourcePath = relativeSourcePath
    self.sourcePath = sourcePath
    self.sourceHash = sourceHash
    self.contractHash = contractHash
  }
}

/// Generated-only state owned by one configured module. `projectInputs` uses paths relative to
/// the config file, exactly as written to `dfyconfig.toml`.
public struct ProofManifestModule: Codable, Equatable, Sendable {
  public let moduleName: String
  public let integerModel: VerificationIntegerModel
  public let textProfile: VerificationTextProfile
  public let supportPath: String
  public let supportHash: String
  public let configPath: String
  public let configHash: String
  public let projectInputs: [String]
  public let sourceInputs: [ProofManifestSourceInput]

  public init(
    moduleName: String,
    integerModel: VerificationIntegerModel,
    textProfile: VerificationTextProfile = .asciiNoCR,
    supportPath: String,
    supportHash: String,
    configPath: String,
    configHash: String,
    projectInputs: [String],
    sourceInputs: [ProofManifestSourceInput]
  ) {
    self.moduleName = moduleName
    self.integerModel = integerModel
    self.textProfile = textProfile
    self.supportPath = supportPath
    self.supportHash = supportHash
    self.configPath = configPath
    self.configHash = configHash
    self.projectInputs = projectInputs.sorted()
    self.sourceInputs = sourceInputs.sorted { $0.relativeSourcePath < $1.relativeSourcePath }
  }
}

/// A stable, portable description of one source-to-proof mapping. Paths in a
/// manifest are relative to the workspace root; absolute paths are accepted by
/// the initializer for callers but are normalized by the store before writing.
public struct ProofManifestEntry: Codable, Equatable, Sendable {
  public let moduleName: String
  public let integerModel: VerificationIntegerModel
  public let textProfile: VerificationTextProfile
  public let sourcePath: String
  public let generatedPath: String
  public let proofPath: String
  public let sourceHash: String
  public let contractHash: String
  public let dependencyHash: String
  public let declarationSymbolIDs: [String]
  public let dependencies: [RenderedDafnyDependency]
  public let generatedHash: String
  public let proofHash: String?

  public init(
    moduleName: String,
    integerModel: VerificationIntegerModel = .mathematical,
    textProfile: VerificationTextProfile = .asciiNoCR,
    sourcePath: String,
    generatedPath: String,
    proofPath: String,
    sourceHash: String,
    contractHash: String = "",
    dependencyHash: String = "",
    declarationSymbolIDs: [String] = [],
    dependencies: [RenderedDafnyDependency] = [],
    generatedHash: String,
    proofHash: String? = nil
  ) {
    self.moduleName = moduleName
    self.integerModel = integerModel
    self.textProfile = textProfile
    self.sourcePath = sourcePath
    self.generatedPath = generatedPath
    self.proofPath = proofPath
    self.sourceHash = sourceHash
    self.contractHash = contractHash
    self.dependencyHash = dependencyHash
    self.declarationSymbolIDs = declarationSymbolIDs.sorted()
    self.dependencies = dependencies.sorted {
      if $0.relativeSourcePath != $1.relativeSourcePath {
        return $0.relativeSourcePath < $1.relativeSourcePath
      }
      if $0.symbolID != $1.symbolID { return $0.symbolID < $1.symbolID }
      return $0.kind.rawValue < $1.kind.rawValue
    }
    self.generatedHash = generatedHash
    self.proofHash = proofHash
  }
}

public struct ProofManifest: Codable, Equatable, Sendable {
  public let schemaVersion: Int
  public let toolVersion: String
  public let dafnyVersion: String
  public let modules: [ProofManifestModule]
  public let entries: [ProofManifestEntry]

  /// Entries are sorted on the way in so two runs that discovered the same
  /// sources in a different order still produce the same file.
  public init(
    toolVersion: String = ProofManifestConstants.defaultToolVersion,
    dafnyVersion: String = "4.11.0",
    modules: [ProofManifestModule] = [],
    entries: [ProofManifestEntry] = []
  ) {
    self.schemaVersion = ProofManifestConstants.schemaVersion
    self.toolVersion = toolVersion
    self.dafnyVersion = dafnyVersion
    self.modules = modules.sorted { $0.moduleName < $1.moduleName }
    self.entries = entries.sorted { lhs, rhs in
      if lhs.moduleName != rhs.moduleName { return lhs.moduleName < rhs.moduleName }
      return lhs.sourcePath < rhs.sourcePath
    }
  }

  /// Sorted keys and the trailing newline make the manifest diff-friendly and
  /// byte-stable; slashes stay unescaped so paths read as paths. Changing any of
  /// these flags rewrites every committed manifest.
  public func encoded() throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    return try encoder.encode(self) + Data("\n".utf8)
  }

  public func write(to url: URL) throws {
    try AtomicFileWriter.write(try encoded(), to: url)
  }

  public static func load(from url: URL) throws -> ProofManifest {
    let data = try Data(contentsOf: url)
    // An older manifest fails field decoding with a raw coding-key error, which reads as a tool
    // defect rather than the rule. The schema is probed first so the message is the action:
    // regenerate the workspace with the current tool.
    struct SchemaProbe: Decodable { let schemaVersion: Int }
    if let probe = try? JSONDecoder().decode(SchemaProbe.self, from: data),
      probe.schemaVersion != ProofManifestConstants.schemaVersion
    {
      throw WorkspaceError.invalidConfiguration(
        "Proof manifest at '\(url.path)' uses schema v\(probe.schemaVersion); this tool writes "
          + "v\(ProofManifestConstants.schemaVersion). Run 'lemmaswift check' to regenerate the workspace."
      )
    }
    return try JSONDecoder().decode(Self.self, from: data)
  }

  public func entry(moduleName: String, sourcePath: String) -> ProofManifestEntry? {
    entries.first { $0.moduleName == moduleName && $0.sourcePath == sourcePath }
  }

  public func module(named moduleName: String) -> ProofManifestModule? {
    modules.first { $0.moduleName == moduleName }
  }
}

/// The manifest's file operations as an injectable value, for callers that hold a
/// store rather than reach for `ProofManifest`'s own static members. `save` and
/// `load` forward unchanged; `validateUnique` exists only here.
public struct ProofManifestStore: Sendable {
  public init() {}

  public func save(_ manifest: ProofManifest, to url: URL) throws {
    try manifest.write(to: url)
  }

  public func load(from url: URL) throws -> ProofManifest {
    try ProofManifest.load(from: url)
  }

  /// A module plus a source path identifies a row. Two rows sharing one is a
  /// corrupt manifest, not a merge to resolve.
  public func validateUnique(_ entries: [ProofManifestEntry]) throws {
    var seen = Set<String>()
    for entry in entries {
      let key = "\(entry.moduleName)\u{1f}\(entry.sourcePath)"
      guard seen.insert(key).inserted else {
        throw ProofManifestError.duplicateEntry(
          moduleName: entry.moduleName,
          sourcePath: entry.sourcePath
        )
      }
    }
  }

  public func validateUnique(_ modules: [ProofManifestModule]) throws {
    var seen = Set<String>()
    for module in modules {
      guard seen.insert(module.moduleName).inserted else {
        throw ProofManifestError.malformed(
          "Duplicate proof manifest module record for \(module.moduleName)."
        )
      }
    }
  }
}

public enum ProofManifestError: Error, Equatable, CustomStringConvertible {
  case malformed(String)
  case duplicateEntry(moduleName: String, sourcePath: String)
  case missingEntry(moduleName: String, sourcePath: String)
  case additionsOnlyViolation(path: String, issues: [String])
  case staleWorkspace(ProofFreshnessReport)

  public var description: String {
    switch self {
    case .malformed(let message): return message
    case .duplicateEntry(let module, let source):
      return "Duplicate proof manifest entry for \(module):\(source)."
    case .missingEntry(let module, let source):
      return "Missing proof manifest entry for \(module):\(source)."
    case .additionsOnlyViolation(let path, let issues):
      return "Manual proof is not additions-only at \(path): \(issues.joined(separator: "; "))."
    case .staleWorkspace(let report):
      let entryCount = report.staleEntries.count + report.staleManifestEntries.count
      let moduleCount = report.staleModules.count + report.staleManifestModules.count
      return "Proof workspace is stale (\(entryCount) source entries, \(moduleCount) modules)."
    }
  }
}

/// The hashes a manifest row is made of. A thin domain wrapper over the compiler's
/// digest so every stage names the same thing the same way.
public enum ProofHashing {
  public static func file(_ url: URL) throws -> String {
    SourceDigest.sha256(bytes: Array(try Data(contentsOf: url)))
  }

  public static func text(_ value: String) -> String {
    SourceDigest.sha256(value)
  }

  /// Hashes only the `//@` contract lines, so reformatting a function body does
  /// not invalidate a proof while editing a contract does.
  public static func contractText(in source: String) -> String {
    let lines = source.split(whereSeparator: \.isNewline).map(String.init)
      .filter { line in
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("//@")
      }
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    return text(lines.joined(separator: "\n"))
  }
}
