// What `lemmaswift.toml` declares: the modules of a workspace and where each one
// keeps its Swift sources and its Dafny proofs. Every later stage — discovery,
// generation, freshness — resolves its paths through this type.

import Foundation
import LemmaSwiftCompiler

/// One `[[modules]]` table. `sourceRoot` and `proofRoot` are as written in the
/// configuration file; resolve them with `LemmaSwiftConfiguration.absoluteURL(for:)`
/// so a relative root stays anchored to the file that declared it.
public struct ModuleConfiguration: Equatable, Sendable {
  public let name: String
  public let sourceRoot: String
  public let proofRoot: String
  public let integerModel: VerificationIntegerModel
  public let textProfile: VerificationTextProfile

  public init(
    name: String,
    sourceRoot: String,
    proofRoot: String,
    integerModel: VerificationIntegerModel = .mathematical,
    textProfile: VerificationTextProfile = .asciiNoCR
  ) {
    self.name = name
    self.sourceRoot = sourceRoot
    self.proofRoot = proofRoot
    self.integerModel = integerModel
    self.textProfile = textProfile
  }
}

/// A parsed `lemmaswift.toml`. `baseDirectory` is the directory that contained the
/// file, and is the root every manifest path is recorded relative to.
public struct LemmaSwiftConfiguration: Equatable, Sendable {
  public let version: Int
  public let modules: [ModuleConfiguration]
  public let baseDirectory: URL

  public init(version: Int, modules: [ModuleConfiguration], baseDirectory: URL) {
    self.version = version
    self.modules = modules
    self.baseDirectory = baseDirectory
  }

  /// Anchors the configuration to the directory holding the file, so moving the
  /// checkout moves every relative root with it.
  public static func load(from fileURL: URL) throws -> LemmaSwiftConfiguration {
    let source = try String(contentsOf: fileURL, encoding: .utf8)
    return try parse(source, baseDirectory: fileURL.deletingLastPathComponent())
  }

  /// Throws `WorkspaceError.invalidConfiguration` on the first problem found, so a
  /// bad key fails before any stage of the pipeline touches the file system.
  public static func parse(
    _ source: String,
    baseDirectory: URL
  ) throws -> LemmaSwiftConfiguration {
    var parser = ConfigurationParser(baseDirectory: baseDirectory)
    return try parser.parse(source)
  }

  /// The module owning `sourceURL`. When roots nest, the longest matching root
  /// wins, so an inner module is never shadowed by the outer one containing it.
  public func module(containing sourceURL: URL) -> ModuleConfiguration? {
    modules
      .filter { module in
        let root = absoluteURL(for: module.sourceRoot).standardizedFileURL.path
        let source = sourceURL.standardizedFileURL.path
        return source == root || source.hasPrefix(root + "/")
      }
      .max {
        absoluteURL(for: $0.sourceRoot).standardizedFileURL.path.count
          < absoluteURL(for: $1.sourceRoot).standardizedFileURL.path.count
      }
  }

  /// Resolves a configured path: absolute paths are taken as written, relative
  /// ones are anchored to the directory the configuration file came from.
  public func absoluteURL(for configuredPath: String) -> URL {
    if configuredPath.hasPrefix("/") {
      return URL(fileURLWithPath: configuredPath)
    }
    return baseDirectory.appendingPathComponent(configuredPath)
  }
}
