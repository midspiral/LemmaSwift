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
    let report = try generate(configuration: configuration, options: inputs.options)
    guard !report.artifacts.isEmpty else {
      LemmaSwiftCommand.writeError(
        "check: no source carries a '//@ verify' annotation, so there is nothing to prove.\n"
      )
      return 1
    }
    describe(report)
    if emitOnly { return 0 }

    return try verify(report.configURLs, options: inputs.options)
  }

  /// A path selects its whole configured module. Every source in that module participates in
  /// compilation and the complete explicit-input project is verified in one Dafny invocation.
  private static func generate(
    configuration: LemmaSwiftConfiguration,
    options: Options
  ) throws -> ProofGenerationReport {
    let generator = ProofWorkspaceGenerator(
      configuration: configuration,
      moduleRenderer: ClosureDafnyModuleArtifactRenderer(render),
      options: ProofGenerationOptions(
        toolVersion: LemmaSwiftVersion.current,
        dafnyVersion: DafnyBackend.supportedDafnyVersion,
        onlySourcePaths: Set(options.paths)
      )
    )
    // regenerate(), not generate(): generate() preserves an existing .dfy verbatim, which is
    // right for "do not clobber" but wrong for "check the current source" — a changed contract
    // would leave the old obligations in the file Dafny reads, and check would certify a proof
    // of the previous contract. regenerate() merges the new generated text forward while still
    // carrying a human's additions across.
    return try generator.regenerate()
  }

  /// The configured module is the compilation unit. Source ownership is recovered only after
  /// resolution, lowering, global name allocation, and dependency analysis have all completed.
  private static let render: @Sendable (DafnyProofModuleUnit) throws -> RenderedDafnyModule = {
    unit in
    let frontend = SwiftSourceFrontend()
    let rawFiles = unit.sources.map {
      frontend.parse(
        source: $0.sourceText,
        sourcePath: $0.relativeSourcePath,
        moduleName: unit.moduleName
      )
    }
    let typed = try SemanticResolver(defaultModuleName: unit.moduleName)
      .resolveOrThrow(RawExtractionBundle(files: rawFiles))
    let lowered = try VerificationLowerer(
      integerModel: unit.integerModel,
      textProfile: unit.textProfile
    ).lowerOrThrow(typed)
    let plan = try DafnyBackend().emissionPlan(lowered)
    return RenderedDafnyModule(
      moduleName: plan.moduleName,
      textProfile: plan.textProfile,
      supportText: plan.supportText,
      sources: plan.sources.map { source in
        RenderedDafnySource(
          relativeSourcePath: source.sourcePath,
          declarationSymbolIDs: source.declarationSymbolIDs,
          dependencies: source.dependencies.map { dependency in
            let kind: RenderedDafnyDependencyKind
            switch dependency.kind {
            case .datatype: kind = .datatype
            case .verifiedCallable: kind = .verifiedCallable
            case .trustedCallable: kind = .trustedCallable
            }
            return RenderedDafnyDependency(
              symbolID: dependency.symbolID,
              relativeSourcePath: dependency.sourcePath,
              kind: kind
            )
          },
          text: source.text
        )
      }
    )
  }

  /// A newly seeded `.dfy` is called out: nothing has reviewed it, and the next run will
  /// preserve whatever a human adds to it.
  private static func describe(_ report: ProofGenerationReport) {
    for artifact in report.artifacts {
      let note = artifact.seededManualProof ? " (new proof file)" : ""
      LemmaSwiftCommand.writeOutput(
        "check: rendered \(artifact.proofPath) [integer model: "
          + "\(artifact.integerModel.rawValue); text profile: \(artifact.textProfile.rawValue)]"
          + "\(note)\n"
      )
    }
    LemmaSwiftCommand.writeOutput("check: manifest \(report.manifestURL.path)\n")
  }

  /// Dafny's own transcript is passed through untouched: when a proof fails, its message is
  /// the useful one, and paraphrasing it would hide which obligation went unproved.
  private static func verify(_ configURLs: [URL], options: Options) throws -> Int {
    let runner = DafnyRunner(
      configuration: DafnyRunnerConfiguration(
        timeout: options.timeout ?? 120
      )
    )
    var failed = false
    for configURL in configURLs {
      let result = try runner.verify(configurationURL: configURL)
      let transcript = result.stdout.isEmpty ? result.stderr : result.stdout
      LemmaSwiftCommand.writeOutput(transcript.hasSuffix("\n") ? transcript : transcript + "\n")
      if !result.succeeded { failed = true }
    }

    guard !failed else {
      LemmaSwiftCommand.writeError("check: Dafny reported unproved obligations.\n")
      return 1
    }
    LemmaSwiftCommand.writeOutput(
      "check: verified by Dafny \(DafnyBackend.supportedDafnyVersion).\n"
    )
    return 0
  }
}
