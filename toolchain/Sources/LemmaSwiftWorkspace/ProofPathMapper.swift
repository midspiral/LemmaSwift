import Foundation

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

  public func paths(
    for sourceURL: URL,
    module: ModuleConfiguration,
    configuration: LemmaSwiftConfiguration
  ) throws -> ProofArtifactPaths {
    let sourceRoot = configuration.absoluteURL(for: module.sourceRoot).standardizedFileURL
    let proofRoot = configuration.absoluteURL(for: module.proofRoot).standardizedFileURL
    let source = sourceURL.standardizedFileURL
    let rootPath = sourceRoot.path
    let sourcePath = source.path

    guard sourcePath.hasPrefix(rootPath + "/") else {
      throw WorkspaceError.sourceOutsideModule(sourcePath)
    }

    let relativePath = String(sourcePath.dropFirst(rootPath.count + 1))
    let relativeURL = URL(fileURLWithPath: relativePath)
    let relativeDirectory = relativeURL.deletingLastPathComponent().relativePath
    let baseName = relativeURL.deletingPathExtension().lastPathComponent
    let outputDirectory =
      relativeDirectory == "."
      ? proofRoot
      : proofRoot.appendingPathComponent(relativeDirectory)

    return ProofArtifactPaths(
      moduleName: module.name,
      sourcePath: sourcePath,
      generatedPath: outputDirectory.appendingPathComponent("\(baseName).dfy.gen").path,
      proofPath: outputDirectory.appendingPathComponent("\(baseName).dfy").path
    )
  }
}
