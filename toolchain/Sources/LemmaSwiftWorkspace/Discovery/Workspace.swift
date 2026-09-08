// Finds what a command should work on: the Swift files under the paths it was
// given, the module each file belongs to, and the nearest lemmaswift.toml. This
// is the first stage of the pipeline — everything downstream (extract, resolve,
// lower, render, run) consumes the files this type hands back.
//
// WorkspaceError, at the bottom, is the failure vocabulary of this whole target:
// five of its six cases are raised here, the sixth by configuration parsing.

import Foundation
import LemmaSwiftCompiler

public struct Workspace: Sendable {
  public init() {}

  /// Directories are searched recursively; a file argument must already be Swift.
  /// Results are de-duplicated and path-sorted so two runs see the same order.
  public func discoverSwiftFiles(at paths: [String]) throws -> [URL] {
    guard !paths.isEmpty else {
      throw WorkspaceError.noSwiftSources("No input paths were provided.")
    }

    let workingDirectory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    var files: Set<URL> = []
    for path in paths {
      let url = absoluteURL(for: path, relativeTo: workingDirectory).standardizedFileURL
      files.formUnion(try swiftFiles(at: url, argument: path))
    }

    guard !files.isEmpty else {
      throw WorkspaceError.noSwiftSources(
        "No Swift source files were found under the provided paths."
      )
    }
    return files.sorted { $0.path < $1.path }
  }

  /// Parses every discovered file into Raw IR. With a configuration present each
  /// file must belong to a configured module; without one, callers may name the
  /// module themselves.
  public func extract(
    paths: [String],
    configuration: LemmaSwiftConfiguration?,
    fallbackModuleName: String?,
    frontend: any SourceFrontend,
    compilerBindings: (any CompilerBindingProvider)? = nil
  ) throws -> RawExtractionBundle {
    let files = try discoverSwiftFiles(at: paths)
    let workingDirectory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    var rawFiles: [RawSourceFile] = []
    var bindingSources: [CompilerBindingSource] = []
    for fileURL in files {
      guard let source = try? String(contentsOf: fileURL, encoding: .utf8) else {
        throw WorkspaceError.unreadableSource(fileURL.path)
      }
      let owningModuleName = try moduleName(
        of: fileURL,
        configuration: configuration,
        fallbackModuleName: fallbackModuleName
      )
      let sourcePath = logicalSourcePath(
        for: fileURL,
        relativeTo: configuration?.baseDirectory ?? workingDirectory
      )
      rawFiles.append(
        frontend.parse(source: source, sourcePath: sourcePath, moduleName: owningModuleName)
      )
      bindingSources.append(
        CompilerBindingSource(
          absolutePath: fileURL.path,
          logicalPath: sourcePath,
          moduleName: owningModuleName
        )
      )
    }
    let bundle = RawExtractionBundle(files: rawFiles)
    guard let compilerBindings else { return bundle }
    return try compilerBindings.bind(bundle, sources: bindingSources)
  }

  /// Where the proofs for the given paths would live. Every discovered file must
  /// belong to a configured module: there is no default proof root for a source
  /// the configuration does not claim.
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

  /// Walks up from `directory` to the file-system root, so a command run deep in a
  /// package still finds the workspace it belongs to.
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

  /// What one command-line argument contributes. `argument` is carried alongside the
  /// resolved URL so a failure names the path the caller typed, not its expansion.
  private func swiftFiles(at url: URL, argument: String) throws -> Set<URL> {
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
      throw WorkspaceError.pathDoesNotExist(argument)
    }
    if isDirectory.boolValue { return try swiftFiles(under: url) }
    guard url.pathExtension == "swift" else {
      throw WorkspaceError.unsupportedSourcePath(argument)
    }
    return [url]
  }

  private func swiftFiles(under directory: URL) throws -> Set<URL> {
    guard
      let enumerator = FileManager.default.enumerator(
        at: directory,
        includingPropertiesForKeys: [.isRegularFileKey],
        options: [.skipsHiddenFiles, .skipsPackageDescendants]
      )
    else {
      throw WorkspaceError.unreadableSource(directory.path)
    }
    var files: Set<URL> = []
    for case let fileURL as URL in enumerator where fileURL.pathExtension == "swift" {
      files.insert(fileURL.standardizedFileURL)
    }
    return files
  }

  /// With a configuration present the module is not optional: a file it does not
  /// claim fails the run rather than falling back to the caller's name.
  private func moduleName(
    of fileURL: URL,
    configuration: LemmaSwiftConfiguration?,
    fallbackModuleName: String?
  ) throws -> String? {
    guard let configuration else { return fallbackModuleName }
    guard let module = configuration.module(containing: fileURL) else {
      throw WorkspaceError.sourceOutsideModule(fileURL.path)
    }
    return module.name
  }

  private func logicalSourcePath(for sourceURL: URL, relativeTo baseURL: URL) -> String {
    let sourcePath = sourceURL.standardizedFileURL.path
    let basePath = baseURL.standardizedFileURL.path
    guard sourcePath.hasPrefix(basePath + "/") else { return sourcePath }
    return String(sourcePath.dropFirst(basePath.count + 1))
  }
}

/// Everything that can go wrong before verification starts. `Equatable` because
/// tests match on the case, `CustomStringConvertible` because the CLI prints it.
public enum WorkspaceError: Error, Equatable, CustomStringConvertible {
  case invalidConfiguration(String)
  case pathDoesNotExist(String)
  case unsupportedSourcePath(String)
  case noSwiftSources(String)
  case sourceOutsideModule(String)
  case unreadableSource(String)

  public var description: String {
    switch self {
    case .invalidConfiguration(let message): message
    case .pathDoesNotExist(let path): "Path does not exist: \(path)"
    case .unsupportedSourcePath(let path): "Expected a Swift source file, got: \(path)"
    case .noSwiftSources(let message): message
    case .sourceOutsideModule(let path): "Source is outside every configured module: \(path)"
    case .unreadableSource(let path): "Could not read Swift source: \(path)"
    }
  }
}
