// The `freshness` subcommand: does every recorded proof still match the source it was generated
// from? Reads the manifest and re-checks it, without rendering or proving anything.
//
// This is what a build asks before trusting a committed proof. The checker existed and had no
// caller, which meant nothing ever asked the question.

import Foundation
import LemmaSwiftCompiler
import LemmaSwiftDafny
import LemmaSwiftWorkspace

enum FreshnessCommand {
  /// Exits nonzero when any proof is stale or any manifest row no longer maps to a source, so a
  /// CI step can gate on it.
  static func run(_ inputs: CommandInputs) throws -> Int {
    guard let configuration = inputs.configuration else {
      throw CommandError("freshness requires lemmaswift.toml or --config <path>.")
    }
    let report = try ProofWorkspaceFreshnessChecker(
      configuration: configuration,
      options: ProofGenerationOptions(
        toolVersion: LemmaSwiftVersion.current,
        dafnyVersion: DafnyBackend.supportedDafnyVersion
      )
    ).check()

    for result in report.results where !result.issues.isEmpty {
      let reasons = result.issues.map(\.rawValue).joined(separator: ", ")
      LemmaSwiftCommand.writeError("\(result.sourcePath): stale (\(reasons))\n")
    }
    for entry in report.staleManifestEntries {
      LemmaSwiftCommand.writeError(
        "\(entry.sourcePath): recorded in the manifest but no longer a verified source\n"
      )
    }
    for result in report.moduleResults where !result.issues.isEmpty {
      let reasons = result.issues.map(\.rawValue).joined(separator: ", ")
      LemmaSwiftCommand.writeError("module \(result.moduleName): stale (\(reasons))\n")
    }
    for module in report.staleManifestModules {
      LemmaSwiftCommand.writeError(
        "module \(module.moduleName): recorded in the manifest but no longer configured\n"
      )
    }

    guard report.isFresh else {
      LemmaSwiftCommand.writeError(
        "freshness: proofs do not match their sources. Run 'lemmaswift regen'.\n"
      )
      return 1
    }
    LemmaSwiftCommand.writeOutput(
      "freshness: every proof matches the source it was generated from.\n")
    return 0
  }
}
