// Decides what a subcommand actually runs against: which lemmaswift.toml to honour,
// which source paths to read, and the shared extract that turns them into Raw IR.
// Sits between argv parsing and the pipeline's extract stage.

import Foundation
import LemmaSwiftCompiler
import LemmaSwiftSourceKit
import LemmaSwiftSwiftFrontend
import LemmaSwiftWorkspace

/// Everything a subcommand needs once argv is parsed, built once per run so that
/// configuration loading and path resolution always happen in the same order.
struct CommandInputs {
  let options: Options
  let workspace: Workspace
  let configuration: LemmaSwiftConfiguration?
  let paths: [String]

  /// Order is observable: a bad `--config` is reported before a missing path is.
  static func resolve(options: Options) throws -> CommandInputs {
    let workspace = Workspace()
    let configuration = try loadConfiguration(options: options, workspace: workspace)
    let paths = try effectivePaths(options.paths, configuration: configuration)
    return CommandInputs(
      options: options,
      workspace: workspace,
      configuration: configuration,
      paths: paths
    )
  }

  /// Shared by `extract` and `info`, which differ only in how they render the result.
  func extractRawBundle() throws -> RawExtractionBundle {
    try workspace.extract(
      paths: paths,
      configuration: configuration,
      fallbackModuleName: options.moduleName,
      frontend: SwiftSourceFrontend(),
      compilerBindings: SourceKitCompilerBindingProvider()
    )
  }

  /// An explicit `--config` wins; otherwise the nearest lemmaswift.toml above the
  /// working directory is used, and running without one is legal.
  private static func loadConfiguration(
    options: Options,
    workspace: Workspace
  ) throws -> LemmaSwiftConfiguration? {
    let fileManager = FileManager.default
    let workingDirectory = URL(fileURLWithPath: fileManager.currentDirectoryPath)
    let configurationURL: URL?

    if let path = options.configurationPath {
      configurationURL =
        path.hasPrefix("/")
        ? URL(fileURLWithPath: path)
        : workingDirectory.appendingPathComponent(path)
    } else {
      configurationURL = workspace.locateConfiguration(startingAt: workingDirectory)
    }

    guard let configurationURL else { return nil }
    return try LemmaSwiftConfiguration.load(from: configurationURL)
  }

  /// Explicit paths win over the configured source roots; with neither there is
  /// nothing to read, which is a usage error rather than an empty result.
  private static func effectivePaths(
    _ paths: [String],
    configuration: LemmaSwiftConfiguration?
  ) throws -> [String] {
    if !paths.isEmpty { return paths }
    if let configuration {
      // A module with explicit `sources` contributes what its entries name, so the
      // default read set matches what generation reads: never a neighbour under the
      // same root that the selection leaves out.
      return configuration.modules.flatMap { module -> [String] in
        let root = configuration.absoluteURL(for: module.sourceRoot)
        guard let entries = module.sources else { return [root.path] }
        return entries.map { root.appendingPathComponent($0).standardizedFileURL.path }
      }
    }
    throw CommandError("Provide at least one Swift file or directory.")
  }
}
