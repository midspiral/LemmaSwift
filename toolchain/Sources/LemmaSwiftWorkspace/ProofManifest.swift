import Foundation
import LemmaSwiftCompiler

public enum ProofManifestConstants {
  public static let schemaVersion = 1
  public static let defaultToolVersion = "0.1.0"
}

/// A stable, portable description of one source-to-proof mapping. Paths in a
/// manifest are relative to the workspace root; absolute paths are accepted by
/// the initializer for callers but are normalized by the store before writing.
public struct ProofManifestEntry: Codable, Equatable, Sendable {
  public let moduleName: String
  public let sourcePath: String
  public let generatedPath: String
  public let proofPath: String
  public let sourceHash: String
  public let contractHash: String
  public let dependencyHash: String
  public let generatedHash: String
  public let proofHash: String?

  public init(
    moduleName: String,
    sourcePath: String,
    generatedPath: String,
    proofPath: String,
    sourceHash: String,
    contractHash: String = "",
    dependencyHash: String = "",
    generatedHash: String,
    proofHash: String? = nil
  ) {
    self.moduleName = moduleName
    self.sourcePath = sourcePath
    self.generatedPath = generatedPath
    self.proofPath = proofPath
    self.sourceHash = sourceHash
    self.contractHash = contractHash
    self.dependencyHash = dependencyHash
    self.generatedHash = generatedHash
    self.proofHash = proofHash
  }

  public var generatedFileHash: String { generatedHash }
  public var manualProofHash: String? { proofHash }
}

public struct ProofManifest: Codable, Equatable, Sendable {
  public let schemaVersion: Int
  public let toolVersion: String
  public let dafnyVersion: String
  public let entries: [ProofManifestEntry]

  public init(
    toolVersion: String = ProofManifestConstants.defaultToolVersion,
    dafnyVersion: String = "4.11.0",
    entries: [ProofManifestEntry] = []
  ) {
    self.schemaVersion = ProofManifestConstants.schemaVersion
    self.toolVersion = toolVersion
    self.dafnyVersion = dafnyVersion
    self.entries = entries.sorted { lhs, rhs in
      if lhs.moduleName != rhs.moduleName { return lhs.moduleName < rhs.moduleName }
      return lhs.sourcePath < rhs.sourcePath
    }
  }

  public func encoded() throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    return try encoder.encode(self) + Data("\n".utf8)
  }

  public func write(to url: URL) throws {
    try AtomicFileWriter.write(try encoded(), to: url)
  }

  public static func load(from url: URL) throws -> ProofManifest {
    try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
  }

  public func entry(moduleName: String, sourcePath: String) -> ProofManifestEntry? {
    entries.first { $0.moduleName == moduleName && $0.sourcePath == sourcePath }
  }
}

public enum ProofFreshnessIssue: String, Codable, Equatable, Sendable {
  case missingManifestEntry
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
      return "Proof workspace is stale (\(report.staleEntries.count) entries)."
    }
  }
}

public struct ProofManifestStore: Sendable {
  public init() {}

  public func save(_ manifest: ProofManifest, to url: URL) throws {
    try manifest.write(to: url)
  }

  public func load(from url: URL) throws -> ProofManifest {
    try ProofManifest.load(from: url)
  }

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
}

enum AtomicFileWriter {
  static func write(_ data: Data, to destination: URL) throws {
    let manager = FileManager.default
    try manager.createDirectory(
      at: destination.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    let temporary = destination.deletingLastPathComponent()
      .appendingPathComponent(".\(destination.lastPathComponent).tmp-\(UUID().uuidString)")
    try data.write(to: temporary, options: .atomic)
    if manager.fileExists(atPath: destination.path) {
      _ = try manager.replaceItemAt(destination, withItemAt: temporary, backupItemName: nil, options: [])
    } else {
      try manager.moveItem(at: temporary, to: destination)
    }
  }
}

public enum ProofHashing {
  public static func file(_ url: URL) throws -> String {
    SourceDigest.sha256(bytes: Array(try Data(contentsOf: url)))
  }

  public static func text(_ value: String) -> String {
    SourceDigest.sha256(value)
  }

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
