// The `check` subcommand: the whole pipeline, end to end — resolve and lower the annotated
// Swift, emit Dafny, then run Dafny over it. This is the only command that makes a claim
// about whether the Swift is correct rather than about what the toolchain can see in it.
//
// Writing is delegated to `ProofWorkspaceGenerator` rather than done here, so `check` gets
// the workspace's existing guarantees for free: a human's additions to a `.dfy` are carried
// forward, the manifest records what was proved, and nothing is written unless every source
// rendered. Emitting files directly would quietly overwrite hand-written proofs.

import Foundation
import LemmaSwiftCompiler
import LemmaSwiftDafny
import LemmaSwiftSwiftFrontend
import LemmaSwiftWorkspace

enum CheckCommand {
  /// Returns 0 only when Dafny verified every emitted proof. Every earlier stage fails
  /// closed: a diagnostic anywhere stops the run rather than producing a weaker claim.
  static func run(_ inputs: CommandInputs, emitOnly: Bool) throws -> Int {
    guard let configuration = inputs.configuration else {
      throw CommandError("check requires lemmaswift.toml or --config <path>.")
    }
    // The proof workspace is defined by the configuration, not by argv: Dafny verifies a
    // tree, and proving a subset of one would not establish the tree verifies.
    guard inputs.options.paths.isEmpty else {
      throw CommandError(
        "check verifies the whole configured proof workspace and takes no path arguments."
      )
    }

    let report = try generate(configuration: configuration)
    guard !report.artifacts.isEmpty else {
      LemmaSwiftCommand.writeError(
        "check: no source carries a '//@ verify' annotation, so there is nothing to prove.\n"
      )
      return 1
    }
    describe(report)
    if emitOnly { return 0 }

    return try verify(report.configURLs)
  }

  private static func generate(
    configuration: LemmaSwiftConfiguration
  ) throws -> ProofGenerationReport {
    let generator = ProofWorkspaceGenerator(
      configuration: configuration,
      renderer: ClosureDafnyArtifactRenderer(render),
      options: ProofGenerationOptions(
        toolVersion: LemmaSwiftVersion.current,
        dafnyVersion: DafnyBackend.supportedDafnyVersion
      )
    )
    // regenerate(), not generate(): generate() preserves an existing .dfy verbatim, which is
    // right for "do not clobber" but wrong for "check the current source" — a changed contract
    // would leave the old obligations in the file Dafny reads, and check would certify a proof
    // of the previous contract. regenerate() merges the new generated text forward while still
    // carrying a human's additions across.
    return try generator.regenerate()
  }

  /// One source's worth of the pipeline. Runs per file rather than per module so a proof
  /// lands beside the source it is about and goes stale with that source alone.
  private static let render: @Sendable (DafnyProofSourceUnit) throws -> String = { unit in
    let raw = SwiftSourceFrontend().parse(
      source: unit.sourceText,
      sourcePath: unit.relativeSourcePath,
      moduleName: unit.moduleName
    )
    let typed = try SemanticResolver(defaultModuleName: unit.moduleName)
      .resolveOrThrow(RawExtractionBundle(files: [raw]))
    let lowered = try VerificationLowerer().lowerOrThrow(typed)
    return try DafnyBackend().emit(lowered)
  }

  /// A newly seeded `.dfy` is called out: nothing has reviewed it, and the next run will
  /// preserve whatever a human adds to it.
  private static func describe(_ report: ProofGenerationReport) {
    for artifact in report.artifacts {
      let note = artifact.seededManualProof ? " (new proof file)" : ""
      LemmaSwiftCommand.writeOutput("check: rendered \(artifact.proofPath)\(note)\n")
    }
    LemmaSwiftCommand.writeOutput("check: manifest \(report.manifestURL.path)\n")
  }

  /// Dafny's own transcript is passed through untouched: when a proof fails, its message is
  /// the useful one, and paraphrasing it would hide which obligation went unproved.
  private static func verify(_ configURLs: [URL]) throws -> Int {
    var failed = false
    for configURL in configURLs {
      let result = try DafnyRunner().verify(configurationURL: configURL)
      let transcript = result.stdout.isEmpty ? result.stderr : result.stdout
      LemmaSwiftCommand.writeOutput(transcript.hasSuffix("\n") ? transcript : transcript + "\n")
      if !result.succeeded { failed = true }
    }

    guard !failed else {
      LemmaSwiftCommand.writeError("check: Dafny reported unproved obligations.\n")
      return 1
    }
    LemmaSwiftCommand.writeOutput("check: verified by Dafny \(DafnyBackend.supportedDafnyVersion).\n")
    return 0
  }
}
