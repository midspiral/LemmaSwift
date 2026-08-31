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

    let unfilled = try unfilledLogicalSlots(in: report, configuration: configuration)
    // The legacy empty-braces shape is not parseable Dafny: running the verifier would name
    // a closing brace instead of the work, so those still stop the run at the worklist.
    let unparseable = unfilled.filter { !$0.slot.parseable }
    guard unparseable.isEmpty else {
      describeUnfilled(unparseable)
      return 1
    }
    // Bodyless slots parse: the worklist prints above Dafny's own located errors, everything
    // already defined still verifies, and the run cannot succeed while a slot is pending —
    // the definition is required, not optional.
    if !unfilled.isEmpty { describeUnfilled(unfilled) }
    let verdict = try verify(report.configURLs, options: inputs.options)
    guard unfilled.isEmpty else { return verdict == 0 ? 1 : verdict }
    return verdict
  }

  /// The failure Dafny reports worst: an unfilled `function ... by method` logical body is not
  /// parseable Dafny, so Dafny names a closing brace (`invalid UnaryExpression`) rather than the
  /// work. Scanning the proof files first turns the first check of a fresh workspace into a
  /// worklist that names every owning declaration at once.
  private static func unfilledLogicalSlots(
    in report: ProofGenerationReport,
    configuration: LemmaSwiftConfiguration
  ) throws -> [(artifact: GeneratedProofArtifact, slot: LogicalSlotScan.UnfilledSlot)] {
    var findings: [(artifact: GeneratedProofArtifact, slot: LogicalSlotScan.UnfilledSlot)] = []
    for artifact in report.artifacts {
      let proofURL = configuration.absoluteURL(for: artifact.proofPath)
      let generatedURL = configuration.absoluteURL(for: artifact.generatedPath)
      let text = try String(contentsOf: proofURL, encoding: .utf8)
      // What counts as a slot is the generator's testimony: the bodyless declarations of the
      // .dfy.gen. The checked text alone still reveals the legacy unparseable shape.
      let generatedText = try? String(contentsOf: generatedURL, encoding: .utf8)
      for slot in LogicalSlotScan.unfilledSlots(inProofText: text, generatedText: generatedText) {
        findings.append((artifact, slot))
      }
    }
    return findings
  }

  private static func describeUnfilled(
    _ unfilled: [(artifact: GeneratedProofArtifact, slot: LogicalSlotScan.UnfilledSlot)]
  ) {
    let plural = unfilled.count == 1 ? "body awaits its" : "bodies await their"
    LemmaSwiftCommand.writeError(
      "check: \(unfilled.count) logical \(plural) hand-written definition:\n")
    for finding in unfilled {
      LemmaSwiftCommand.writeError(
        "check:   '\(finding.slot.functionName)' — \(finding.artifact.proofPath):"
          + "\(finding.slot.line + 1) (from \(finding.artifact.sourcePath))\n")
    }
    LemmaSwiftCommand.writeError(
      "check: a statement-shaped '//@ pure' implementation delegates its logical body to a "
        + "generated slot function; add each definition below its declaration in the "
        + "additions-only proof file, then rerun check.\n")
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
      integerModel: unit.integerModel, textProfile: unit.textProfile
    ).lowerOrThrow(typed)
    let plan = try DafnyBackend().emissionPlan(lowered)
    return RenderedDafnyModule(
      moduleName: plan.moduleName,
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
        "check: rendered \(artifact.proofPath) [integer model: \(artifact.integerModel.rawValue); text profile: \(artifact.textProfile.profileIdentity)]\(note)\n"
      )
    }
    LemmaSwiftCommand.writeOutput("check: manifest \(report.manifestURL.path)\n")
  }

  /// Dafny's own transcript is passed through untouched: when a proof fails, its message is
  /// the useful one, and paraphrasing it would hide which obligation went unproved.
  private static func verify(_ configURLs: [URL], options: Options) throws -> Int {
    let runner = DafnyRunner(
      configuration: DafnyRunnerConfiguration(
        timeout: options.timeout ?? 120,
        extraArguments: options.dafnyArguments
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
