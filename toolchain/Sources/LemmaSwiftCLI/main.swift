import Foundation
import LemmaSwiftCompiler
import LemmaSwiftDafny
import LemmaSwiftSwiftFrontend
import LemmaSwiftWorkspace

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

@main
enum LemmaSwiftCommand {
  static func main() {
    do {
      let status = try run(arguments: Array(CommandLine.arguments.dropFirst()))
      if status != 0 { exit(Int32(status)) }
    } catch {
      writeError("error: \(error)\n")
      writeError("Run 'lemmaswift help' for usage.\n")
      exit(1)
    }
  }

  private static func run(arguments: [String]) throws -> Int {
    guard let command = arguments.first else {
      writeOutput(usage)
      return 0
    }

    if command == "help" || command == "--help" || command == "-h" {
      writeOutput(usage)
      return 0
    }
    if command == "version" || command == "--version" {
      writeOutput(
        "lemmaswift \(SwiftSourceFrontend.generatorVersion) "
          + "(raw-ir v\(RawSourceFile.schemaVersion), "
          + "Dafny target \(DafnyBackend.supportedDafnyVersion))\n"
      )
      return 0
    }

    let options = try Options.parse(Array(arguments.dropFirst()))
    let workspace = Workspace()
    let configuration = try loadConfiguration(options: options, workspace: workspace)
    let paths = try effectivePaths(options.paths, configuration: configuration)

    switch command {
    case "extract":
      let bundle = try workspace.extract(
        paths: paths,
        configuration: configuration,
        fallbackModuleName: options.moduleName,
        frontend: SwiftSourceFrontend()
      )
      try writeJSON(bundle, pretty: options.pretty)
      return bundle.files.contains(where: \.hasErrors) ? 1 : 0

    case "info":
      let bundle = try workspace.extract(
        paths: paths,
        configuration: configuration,
        fallbackModuleName: options.moduleName,
        frontend: SwiftSourceFrontend()
      )
      try writeJSON(ContractInfoBundle(rawBundle: bundle), pretty: options.pretty)
      return bundle.files.contains(where: \.hasErrors) ? 1 : 0

    case "proof-paths":
      guard let configuration else {
        throw CommandError("proof-paths requires lemmaswift.toml or --config <path>.")
      }
      try writeJSON(
        workspace.proofPaths(for: paths, configuration: configuration),
        pretty: options.pretty
      )
      return 0

    default:
      throw CommandError("Unknown command '\(command)'.")
    }
  }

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

  private static func effectivePaths(
    _ paths: [String],
    configuration: LemmaSwiftConfiguration?
  ) throws -> [String] {
    if !paths.isEmpty { return paths }
    if let configuration {
      return configuration.modules.map {
        configuration.absoluteURL(for: $0.sourceRoot).path
      }
    }
    throw CommandError("Provide at least one Swift file or directory.")
  }

  private static func writeJSON(_ value: some Encodable, pretty: Bool) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting =
      pretty
      ? [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
      : [.sortedKeys, .withoutEscapingSlashes]
    let data = try encoder.encode(value)
    FileHandle.standardOutput.write(data)
    FileHandle.standardOutput.write(Data([10]))
  }

  private static func writeOutput(_ text: String) {
    FileHandle.standardOutput.write(Data(text.utf8))
  }

  private static func writeError(_ text: String) {
    FileHandle.standardError.write(Data(text.utf8))
  }

  private static let usage = """
    LemmaSwift source-extraction toolchain

    USAGE
      lemmaswift extract [options] <file-or-directory> ...
      lemmaswift info [options] <file-or-directory> ...
      lemmaswift proof-paths [options] <file-or-directory> ...
      lemmaswift version

    OPTIONS
      --config <path>   Use an explicit lemmaswift.toml.
      --module <name>   Module name when no configuration is loaded.
      --compact         Emit compact JSON instead of pretty JSON.

    When paths are omitted, configured source roots are used. extract and info
    return a nonzero status for malformed or ambiguous annotations while still
    printing inspectable diagnostics in JSON.

    """
}

private struct Options {
  var configurationPath: String?
  var moduleName: String?
  var pretty = true
  var paths: [String] = []

  static func parse(_ arguments: [String]) throws -> Options {
    var options = Options()
    var index = 0

    while index < arguments.count {
      let argument = arguments[index]
      switch argument {
      case "--config":
        index += 1
        guard index < arguments.count else {
          throw CommandError("--config requires a path.")
        }
        options.configurationPath = arguments[index]
      case "--module":
        index += 1
        guard index < arguments.count else {
          throw CommandError("--module requires a name.")
        }
        options.moduleName = arguments[index]
      case "--compact":
        options.pretty = false
      default:
        if argument.hasPrefix("-") {
          throw CommandError("Unknown option '\(argument)'.")
        }
        options.paths.append(argument)
      }
      index += 1
    }

    return options
  }
}

private struct CommandError: Error, CustomStringConvertible {
  let message: String

  init(_ message: String) {
    self.message = message
  }

  var description: String { message }
}
