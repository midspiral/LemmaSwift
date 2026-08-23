import Foundation
import LemmaSwiftCompiler
import LemmaSwiftWorkspace
import Testing

@Test
func generatesDeterministicArtifactsAndPreservesManualAdditions() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(
    at: root.appendingPathComponent("Sources/Core"), withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }
  let sourceURL = root.appendingPathComponent("Sources/Core/Score.swift")
  try Data("//@ verify\nfunc score() {}\n".utf8).write(to: sourceURL)
  let configuration = try LemmaSwiftConfiguration.parse(
    #"""
    version = 1
    [[modules]]
    name = "Core"
    sourceRoot = "Sources/Core"
    proofRoot = "Proofs/Core"
    """#,
    baseDirectory: root
  )
  let renderer = ClosureDafnyArtifactRenderer { unit in
    "// generated for \(unit.relativeSourcePath)\nlemma Score() {}\n"
  }
  let workspace = ProofWorkspaceGenerator(configuration: configuration, renderer: renderer)
  let first = try workspace.generate()
  #expect(first.artifacts.count == 1)
  #expect(first.configURLs == [root.appendingPathComponent("Proofs/Core/dfyconfig.toml")])
  let config = try String(contentsOf: first.configURLs[0], encoding: .utf8)
  #expect(config.contains("Score.dfy"))
  #expect(config.contains("__LemmaSwiftSupport.dfy"))
  #expect(!config.contains(".dfy.gen"))
  #expect(!config.contains("**/*.dfy"))
  #expect(
    FileManager.default.fileExists(
      atPath: root.appendingPathComponent("Proofs/Core/__LemmaSwiftSupport.dfy").path
    )
  )
  #expect(try workspace.freshness().isFresh)
  let proofURL = root.appendingPathComponent("Proofs/Core/Score.dfy")
  let generatedURL = root.appendingPathComponent("Proofs/Core/Score.dfy.gen")
  let generated = try String(contentsOf: generatedURL, encoding: .utf8)
  try String(generated.dropLast())
    .appending("\n// hand-written proof\n")
    .write(to: proofURL, atomically: true, encoding: .utf8)
  let second = try workspace.generate()
  #expect(second.artifacts.first?.seededManualProof == false)
  let manual = try String(contentsOf: proofURL, encoding: .utf8)
  #expect(manual.contains("hand-written proof"))
  let changed = ClosureDafnyArtifactRenderer { _ in "// new generated line\nlemma Score() {}\n" }
  let regenerated = try ProofWorkspaceGenerator(configuration: configuration, renderer: changed)
    .regenerate()
  #expect(regenerated.changedPaths.contains(generatedURL.path))
  #expect(try String(contentsOf: proofURL, encoding: .utf8).contains("hand-written proof"))

  let supportURL = root.appendingPathComponent("Proofs/Core/__LemmaSwiftSupport.dfy")
  try "// tampered support\n".write(to: supportURL, atomically: true, encoding: .utf8)
  let staleSupport = try workspace.freshness()
  #expect(
    staleSupport.moduleResults.first?.issues.contains(.staleSupportArtifact) == true
  )
}

@Test
func additionsOnlyRejectsDeletedGeneratedLines() {
  let validation = ProofAdditionsOnly.validate(
    generated: "line one\nline two\n",
    proof: "line one\nmanual addition\n"
  )
  #expect(!validation.isValid)
}

@Test
func changingTheIntegerModelMakesGeneratedProofsStale() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(
    at: root.appendingPathComponent("Sources/Core"),
    withIntermediateDirectories: true
  )
  defer { try? FileManager.default.removeItem(at: root) }
  try Data("//@ verify\nfunc score() {}\n".utf8)
    .write(to: root.appendingPathComponent("Sources/Core/Score.swift"))

  func configuration(_ integerModel: VerificationIntegerModel) throws
    -> LemmaSwiftConfiguration
  {
    try LemmaSwiftConfiguration.parse(
      """
      version = 1
      [[modules]]
      name = "Core"
      sourceRoot = "Sources/Core"
      proofRoot = "Proofs/Core"
      integerModel = "\(integerModel.rawValue)"
      """,
      baseDirectory: root
    )
  }

  let mathematical = try configuration(.mathematical)
  let renderer = ClosureDafnyArtifactRenderer { _ in "// generated\nlemma Score() {}\n" }
  _ = try ProofWorkspaceGenerator(configuration: mathematical, renderer: renderer).generate()

  let checked = try configuration(.swiftChecked)
  let report = try ProofWorkspaceFreshnessChecker(configuration: checked).check()
  #expect(report.results.first?.issues.contains(.staleIntegerModel) == true)
}

@Test
func aPathSelectsItsWholeModuleAndPreservesOtherModuleManifestRows() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  for directory in ["Sources/A", "Sources/B"] {
    try FileManager.default.createDirectory(
      at: root.appendingPathComponent(directory),
      withIntermediateDirectories: true
    )
  }
  for path in ["Sources/A/One.swift", "Sources/A/Two.swift", "Sources/B/One.swift"] {
    try Data("//@ verify\nfunc value() {}\n".utf8)
      .write(to: root.appendingPathComponent(path))
  }
  let configuration = try LemmaSwiftConfiguration.parse(
    """
    version = 1
    [[modules]]
    name = "A"
    sourceRoot = "Sources/A"
    proofRoot = "Proofs/A"

    [[modules]]
    name = "B"
    sourceRoot = "Sources/B"
    proofRoot = "Proofs/B"
    """,
    baseDirectory: root
  )
  let renderer = ClosureDafnyArtifactRenderer {
    "// generated for \($0.moduleName)/\($0.relativeSourcePath)\n"
  }
  let full = ProofWorkspaceGenerator(configuration: configuration, renderer: renderer)
  _ = try full.generate()

  let partial = ProofWorkspaceGenerator(
    configuration: configuration,
    renderer: renderer,
    options: ProofGenerationOptions(onlySourcePaths: ["One.swift"])
  )
  let report = try partial.regenerate()
  #expect(report.artifacts.map(\.moduleName) == ["A", "A", "B"])
  // Both modules contain `One.swift`, so both complete modules are selected. Select one absolute
  // path below to pin the single-module case as well.
  let oneModule = ProofWorkspaceGenerator(
    configuration: configuration,
    renderer: renderer,
    options: ProofGenerationOptions(
      onlySourcePaths: [root.appendingPathComponent("Sources/A/One.swift").path]
    )
  )
  let narrowed = try oneModule.regenerate()
  #expect(narrowed.artifacts.map(\.moduleName) == ["A", "A"])
  #expect(narrowed.configURLs == [root.appendingPathComponent("Proofs/A/dfyconfig.toml")])

  let partiallyInvalid = ProofWorkspaceGenerator(
    configuration: configuration,
    renderer: renderer,
    options: ProofGenerationOptions(
      onlySourcePaths: [
        root.appendingPathComponent("Sources/A/One.swift").path,
        "Missing.swift",
      ]
    )
  )
  #expect(throws: ProofGenerationError.self) {
    _ = try partiallyInvalid.regenerate()
  }

  let manifest = try ProofManifest.load(from: narrowed.manifestURL)
  #expect(manifest.entries.count == 3)
  #expect(manifest.modules.map(\.moduleName) == ["A", "B"])
  #expect(try oneModule.freshness().isFresh)
}
