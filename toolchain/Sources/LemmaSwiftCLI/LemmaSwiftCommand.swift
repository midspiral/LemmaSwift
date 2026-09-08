// Process entry point for the `lemmaswift` executable: turns argv into one
// subcommand run and one exit status. Argument parsing, input resolution and
// output writing live in this target's three sibling files.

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

  /// Options, configuration and paths are all resolved *before* the command
  /// switch, so an unusable invocation reports the bad option or the missing
  /// path rather than the unknown command name. That ordering is observable.
  private static func run(arguments: [String]) throws -> Int {
    guard let command = arguments.first else {
      writeOutput(usage)
      return 0
    }

    if isHelpRequest(command) {
      writeOutput(usage)
      return 0
    }
    if isVersionRequest(command) {
      writeOutput(
        "lemmaswift \(SwiftSourceFrontend.generatorVersion) "
          + "(raw-ir v\(RawSourceFile.schemaVersion), "
          + "Dafny target \(DafnyBackend.supportedDafnyVersion))\n"
      )
      return 0
    }

    let options = try Options.parse(Array(arguments.dropFirst()))
    let inputs = try CommandInputs.resolve(options: options)

    switch command {
    case "extract":
      return try runExtract(inputs)

    case "info":
      return try runInfo(inputs)

    case "bind":
      return try runBind(inputs)

    case "proof-paths":
      return try runProofPaths(inputs)

    case "check":
      return try CheckCommand.run(inputs, emitOnly: options.emitOnly)

    case "regen":
      // Regeneration without proving: the same rendering `check` does, for callers that want the
      // artifacts refreshed without waiting for a prover.
      return try CheckCommand.run(inputs, emitOnly: true)

    case "freshness":
      return try FreshnessCommand.run(inputs)

    default:
      throw CommandError("Unknown command '\(command)'.")
    }
  }

  /// Help and version are answered before `Options.parse`, so `lemmaswift
  /// version --nonsense` still prints the version.
  private static func isHelpRequest(_ command: String) -> Bool {
    command == "help" || command == "--help" || command == "-h"
  }

  private static func isVersionRequest(_ command: String) -> Bool {
    command == "version" || command == "--version"
  }

  /// Malformed annotations are reported as JSON *and* as a nonzero status, so a
  /// build can fail while a human still gets something inspectable to read.
  private static func runExtract(_ inputs: CommandInputs) throws -> Int {
    let bundle = try inputs.extractRawBundle()
    try writeJSON(bundle, pretty: inputs.options.pretty)
    return bundle.files.contains(where: \.hasErrors) ? 1 : 0
  }

  private static func runInfo(_ inputs: CommandInputs) throws -> Int {
    let bundle = try inputs.extractRawBundle()
    try writeJSON(ContractInfoBundle(rawBundle: bundle), pretty: inputs.options.pretty)
    return bundle.files.contains(where: \.hasErrors) ? 1 : 0
  }

  /// The one subcommand with no fallback: without a configuration there is no
  /// module layout to map proof artifacts onto.
  private static func runProofPaths(_ inputs: CommandInputs) throws -> Int {
    guard let configuration = inputs.configuration else {
      throw CommandError("proof-paths requires lemmaswift.toml or --config <path>.")
    }
    try writeJSON(
      inputs.workspace.proofPaths(for: inputs.paths, configuration: configuration),
      pretty: inputs.options.pretty
    )
    return 0
  }

  private static let usage = """
    LemmaSwift source-extraction toolchain

    USAGE
      lemmaswift extract [options] <file-or-directory> ...
      lemmaswift info [options] <file-or-directory> ...
      lemmaswift bind [options] <file-or-directory> ...
      lemmaswift proof-paths [options] <file-or-directory> ...
      lemmaswift check [options] [file] ...
      lemmaswift regen [options] [file] ...
      lemmaswift freshness [options]
      lemmaswift version

    OPTIONS
      --config <path>   Use an explicit lemmaswift.toml.
      --module <name>   Module name when no configuration is loaded.
      --compact         Emit compact JSON instead of pretty JSON.
      --emit-only       check: write the Dafny proof but do not run Dafny.
      --timeout <secs>  check: how long Dafny may run before the run fails.
      --dafny-arg <arg> check: pass an argument through to Dafny; repeatable.

    When paths are omitted, configured module sources are used. extract and info
    return a nonzero status for malformed or ambiguous annotations while still
    printing inspectable diagnostics in JSON.

    bind renders the compiler-binding query plan LemmaSwift would need before
    replacing manual semantic guesses with SourceKit/swiftc evidence. It is
    inspection-only and does not change check or regen.

    check runs the whole pipeline: it resolves and lowers the annotated Swift,
    emits Dafny into the configured proof root, and runs Dafny over it. It exits
    zero only when Dafny proved every obligation. Naming a file selects its whole
    configured module: all module sources are compiled together and that module's
    complete explicit-input Dafny project is verified.

    regen renders without proving. freshness asks whether the committed proofs
    still match their sources, and is what a build gates on.

    """
}
