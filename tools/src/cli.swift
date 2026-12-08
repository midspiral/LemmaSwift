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
    case "regen", "freshness", "proof-paths":
      try runWorkspace(command: command, arguments: Array(arguments.dropFirst()))
    case "extract", "gen", "check":
      let inputs = Array(arguments.dropFirst())
      if command != "extract", try shouldUseWorkspace(command: command, arguments: inputs) {
        try runWorkspace(command: command, arguments: inputs)
      } else {
        try runTranslation(command: command, arguments: inputs)
      }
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
      lemmaswift check [--config <lemmaswift.toml>] [--emit-only] [source-or-directory ...]
      lemmaswift regen [--config <lemmaswift.toml>] [source-or-directory ...]
      lemmaswift freshness [--config <lemmaswift.toml>]
      lemmaswift proof-paths [--config <lemmaswift.toml>] [source-or-directory ...]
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

func runTranslation(command: String, arguments: [String]) throws {
  guard let file = arguments.first, !file.hasPrefix("-"),
    arguments.count == 1 || (arguments.count == 3 && arguments[1] == "--output" && command != "extract") else {
    throw TranslationError("Expected a source path followed by optional --output <generated.dfy>")
  }
  let sourceURL = URL(fileURLWithPath: file).standardizedFileURL
  let output = arguments.count == 3 ? URL(fileURLWithPath: arguments[2]).standardizedFileURL : nil
  if let output {
    guard output.pathExtension == "dfy", output != sourceURL,
      output.resolvingSymlinksInPath() != sourceURL.resolvingSymlinksInPath() else {
      throw TranslationError("Output must be a separate .dfy file")
    }
    guard !FileManager.default.fileExists(atPath: output.path) else {
      throw TranslationError("Output already exists; choose a new .dfy path to preserve proof additions")
    }
  }
  let source = try String(contentsOf: sourceURL, encoding: .utf8)
  if command == "extract" {
    let module = try extractModule(source: source, file: file)
    func encodeContracts(_ contracts: [(kind: String, text: String)]) -> [[String: String]] {
      contracts.map { ["kind": $0.kind, "expression": $0.text] }
    }
    let functions = module.functions.map { function -> [String: Any] in
      var entry: [String: Any] = [
        "name": function.syntax.name.text,
        "syntax": function.syntax.trimmedDescription,
        "contracts": encodeContracts(function.contracts),
      ]
      if let owner = sourceOwner(function.syntax) { entry["owner"] = owner }
      return entry
    }
    let initializers = module.initializers.map { initializer -> [String: Any] in
      var entry: [String: Any] = [
        "name": "init\(initializer.syntax.optionalMark?.text ?? "")",
        "syntax": initializer.syntax.trimmedDescription,
        "contracts": encodeContracts(initializer.contracts),
      ]
      if let owner = sourceOwner(initializer.syntax) { entry["owner"] = owner }
      return entry
    }
    let computedProperties = module.computedProperties.map { property -> [String: Any] in
      var entry: [String: Any] = [
        "name": property.name.text,
        "syntax": property.decl.trimmedDescription,
        "contracts": encodeContracts(property.contracts),
      ]
      if let owner = sourceOwner(property.decl) { entry["owner"] = owner }
      return entry
    }
    let payload: [String: Any] = [
      "functions": functions,
      "initializers": initializers,
      "computedProperties": computedProperties,
    ]
    let data = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
    FileHandle.standardOutput.write(data)
    print("")
    return
  }
  let translated = try translateSource(source, moduleName: "LemmaSwiftInput", file: file)
  var options = DafnyOptions()
  options.datatypes = translated.datatypes
  options.opaqueTypes = translated.opaqueTypes
  options.names = translated.names
  let dafny = try emitDafny(translated.functions, options: options)
  let proof = command == "check" ? try verifyDafny(dafny) : nil
  if let output {
    // Exclusive creation also protects a proof file created after preflight.
    try Data(dafny.utf8).write(to: output, options: .withoutOverwriting)
  } else if command == "gen" {
    print(dafny, terminator: "")
  }
  if let proof { print(proof) }
}
