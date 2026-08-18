import Foundation
import LemmaSwiftCompiler

public struct Workspace: Sendable {
  public init() {}

  public func discoverSwiftFiles(at paths: [String]) throws -> [URL] {
    guard !paths.isEmpty else {
      throw WorkspaceError.noSwiftSources("No input paths were provided.")
    }

    let fileManager = FileManager.default
    let workingDirectory = URL(fileURLWithPath: fileManager.currentDirectoryPath)
    var files: Set<URL> = []

    for path in paths {
      let url = absoluteURL(for: path, relativeTo: workingDirectory).standardizedFileURL
      var isDirectory: ObjCBool = false
      guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
        throw WorkspaceError.pathDoesNotExist(path)
      }

      if !isDirectory.boolValue {
        guard url.pathExtension == "swift" else {
          throw WorkspaceError.unsupportedSourcePath(path)
        }
        files.insert(url)
        continue
      }

      guard
        let enumerator = fileManager.enumerator(
          at: url,
          includingPropertiesForKeys: [.isRegularFileKey],
          options: [.skipsHiddenFiles, .skipsPackageDescendants]
        )
      else {
        throw WorkspaceError.unreadableSource(url.path)
      }

      for case let fileURL as URL in enumerator where fileURL.pathExtension == "swift" {
        files.insert(fileURL.standardizedFileURL)
      }
    }

    guard !files.isEmpty else {
      throw WorkspaceError.noSwiftSources(
        "No Swift source files were found under the provided paths."
      )
    }
    return files.sorted { $0.path < $1.path }
  }

  public func extract(
    paths: [String],
    configuration: LemmaSwiftConfiguration?,
    fallbackModuleName: String?,
    frontend: any SourceFrontend
  ) throws -> RawExtractionBundle {
    let files = try discoverSwiftFiles(at: paths)
    let workingDirectory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    let rawFiles = try files.map { fileURL in
      guard let source = try? String(contentsOf: fileURL, encoding: .utf8) else {
        throw WorkspaceError.unreadableSource(fileURL.path)
      }
      let moduleName: String?
      if let configuration {
        guard let module = configuration.module(containing: fileURL) else {
          throw WorkspaceError.sourceOutsideModule(fileURL.path)
        }
        moduleName = module.name
      } else {
        moduleName = fallbackModuleName
      }
      let sourcePath = logicalSourcePath(
        for: fileURL,
        relativeTo: configuration?.baseDirectory ?? workingDirectory
      )
      return frontend.parse(source: source, sourcePath: sourcePath, moduleName: moduleName)
    }
    return RawExtractionBundle(files: rawFiles)
  }

  public func proofPaths(
    for paths: [String],
    configuration: LemmaSwiftConfiguration
  ) throws -> [ProofArtifactPaths] {
    let mapper = ProofPathMapper()
    return try discoverSwiftFiles(at: paths).map { sourceURL in
      guard let module = configuration.module(containing: sourceURL) else {
        throw WorkspaceError.sourceOutsideModule(sourceURL.path)
      }
      return try mapper.paths(for: sourceURL, module: module, configuration: configuration)
    }
  }

  public func locateConfiguration(startingAt directory: URL) -> URL? {
    let fileManager = FileManager.default
    var candidateDirectory = directory.standardizedFileURL

    while true {
      let candidate = candidateDirectory.appendingPathComponent("lemmaswift.toml")
      if fileManager.fileExists(atPath: candidate.path) { return candidate }
      let parent = candidateDirectory.deletingLastPathComponent()
      if parent.path == candidateDirectory.path { return nil }
      candidateDirectory = parent
    }
  }

  private func absoluteURL(for path: String, relativeTo directory: URL) -> URL {
    path.hasPrefix("/") ? URL(fileURLWithPath: path) : directory.appendingPathComponent(path)
  }

  private func logicalSourcePath(for sourceURL: URL, relativeTo baseURL: URL) -> String {
    let sourcePath = sourceURL.standardizedFileURL.path
    let basePath = baseURL.standardizedFileURL.path
    guard sourcePath.hasPrefix(basePath + "/") else { return sourcePath }
    return String(sourcePath.dropFirst(basePath.count + 1))
  }
}
