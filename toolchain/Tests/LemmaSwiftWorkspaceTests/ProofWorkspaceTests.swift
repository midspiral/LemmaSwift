import Foundation
import LemmaSwiftCompiler
import LemmaSwiftWorkspace
import Testing

@Test
func generatesDeterministicArtifactsAndPreservesManualAdditions() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root.appendingPathComponent("Sources/Core"), withIntermediateDirectories: true)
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
  #expect(first.configURLs == [root.appendingPathComponent("Proofs/dfyconfig.toml")])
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
  let regenerated = try ProofWorkspaceGenerator(configuration: configuration, renderer: changed).regenerate()
  #expect(regenerated.changedPaths.contains(generatedURL.path))
  #expect(try String(contentsOf: proofURL, encoding: .utf8).contains("hand-written proof"))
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
