import Foundation

@main
enum LemmaSwiftCLI {
  static func main() {
    do {
      try run(Array(CommandLine.arguments.dropFirst()))
    } catch {
      writeError("lemmaswift: \(error)\n")
      Foundation.exit(EXIT_FAILURE)
    }
  }

  private static func run(_ arguments: [String]) throws {
    guard let command = arguments.first else {
      print(usage)
      return
    }

    switch command {
    case "extract", "gen", "check":
      try runTranslation(command: command, arguments: Array(arguments.dropFirst()))
    case "bindings":
      let input = try BindingArguments(Array(arguments.dropFirst()))
      let report = try CompilerBindings.load(
        sourcePath: input.sourcePath,
        moduleName: input.moduleName
      )
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
      FileHandle.standardOutput.write(try encoder.encode(report))
      FileHandle.standardOutput.write(Data("\n".utf8))
    case "version", "--version":
      print("lemmaswift 0.1.0-flat-tools")
    case "help", "--help", "-h":
      print(usage)
    default:
      throw CLIError("unknown command '\(command)'\n\n\(usage)")
    }
  }

  private static func writeError(_ message: String) {
    FileHandle.standardError.write(Data(message.utf8))
  }

  private static let usage = """
    Usage:
      lemmaswift bindings <source.swift> [--module <name>]
      lemmaswift extract <source.swift>
      lemmaswift gen <source.swift> [--output <generated.dfy>]
      lemmaswift check <source.swift> [--output <generated.dfy>]
      lemmaswift version

    `check` translates selected functions and verifies their contracts with Dafny.
    """
}

private struct BindingArguments {
  let sourcePath: String
  let moduleName: String

  init(_ arguments: [String]) throws {
    guard let first = arguments.first, !first.hasPrefix("-") else {
      throw CLIError("bindings requires one Swift source path")
    }

    sourcePath = URL(fileURLWithPath: first).standardizedFileURL.path
    guard arguments.count == 1
      || (arguments.count == 3 && arguments[1] == "--module") else {
      throw CLIError("expected one source path followed by optional --module <name>")
    }
    let module = arguments.count == 3 ? arguments[2] : "LemmaSwiftInput"
    guard !module.isEmpty else { throw CLIError("--module cannot be empty") }
    guard !module.hasPrefix("-") else { throw CLIError("--module requires a module name") }
    moduleName = module
  }
}

private struct CLIError: Error, CustomStringConvertible {
  let description: String

  init(_ description: String) {
    self.description = description
  }
}
