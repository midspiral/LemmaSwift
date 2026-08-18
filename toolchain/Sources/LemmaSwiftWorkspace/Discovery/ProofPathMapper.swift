// Where a Swift source's Dafny artifacts live. The proof tree mirrors the source
// tree exactly, so a reader can predict a proof's path from its source path and
// the mapping never depends on the order files were discovered in.

import Foundation

/// The three absolute paths one verified source implies: itself, the generated
/// `.dfy.gen` LemmaSwift owns, and the `.dfy` a human may add to.
public struct ProofArtifactPaths: Codable, Equatable, Sendable {
  public let moduleName: String
  public let sourcePath: String
  public let generatedPath: String
  public let proofPath: String

  public init(moduleName: String, sourcePath: String, generatedPath: String, proofPath: String) {
    self.moduleName = moduleName
    self.sourcePath = sourcePath
    self.generatedPath = generatedPath
    self.proofPath = proofPath
  }
}

public struct ProofPathMapper: Sendable {
  public init() {}

  /// Throws `WorkspaceError.sourceOutsideModule` when the source does not sit under
  /// the module's source root; there is no fallback location for a stray file.
  public func paths(
    for sourceURL: URL,
    module: ModuleConfiguration,
    configuration: LemmaSwiftConfiguration
  ) throws -> ProofArtifactPaths {
    let sourceRoot = configuration.absoluteURL(for: module.sourceRoot).standardizedFileURL
    let proofRoot = configuration.absoluteURL(for: module.proofRoot).standardizedFileURL
    let rootPath = sourceRoot.path
    let sourcePath = sourceURL.standardizedFileURL.path

    guard sourcePath.hasPrefix(rootPath + "/") else {
      throw WorkspaceError.sourceOutsideModule(sourcePath)
    }

    let relativePath = String(sourcePath.dropFirst(rootPath.count + 1))
    let outputDirectory = proofDirectory(for: relativePath, under: proofRoot)
    let baseName = URL(fileURLWithPath: relativePath).deletingPathExtension().lastPathComponent

    return ProofArtifactPaths(
      moduleName: module.name,
      sourcePath: sourcePath,
      generatedPath: outputDirectory.appendingPathComponent("\(baseName).dfy.gen").path,
      proofPath: outputDirectory.appendingPathComponent("\(baseName).dfy").path
    )
  }

  /// A source in a subdirectory of its module lands in the same subdirectory of the
  /// proof root; one directly in the source root lands directly in the proof root.
  private func proofDirectory(for relativePath: String, under proofRoot: URL) -> URL {
    let relativeDirectory = URL(fileURLWithPath: relativePath)
      .deletingLastPathComponent()
      .relativePath
    if relativeDirectory == "." { return proofRoot }
    return proofRoot.appendingPathComponent(relativeDirectory)
  }
}

/// The portable form of a path: relative to `base` when it is inside it, otherwise
/// the bare file name. Manifests record paths this way so a checkout can move
/// between machines without every hash comparison failing.
func proofRelativePath(_ url: URL, to base: URL) -> String {
  let source = url.standardizedFileURL.path
  let root = base.standardizedFileURL.path
  if source.hasPrefix(root + "/") { return String(source.dropFirst(root.count + 1)) }
  return url.lastPathComponent
}
