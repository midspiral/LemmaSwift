import Foundation
import LemmaSwiftCompiler
import LemmaSwiftWorkspace
import Testing

private struct TextProfileWorkspaceFixture {
  let root: URL
  let configuration: LemmaSwiftConfiguration
  let generator: ProofWorkspaceGenerator

  init() throws {
    root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(
      at: root.appendingPathComponent("Sources/Core"),
      withIntermediateDirectories: true
    )
    try Data("//@ verify\nfunc label() {}\n".utf8)
      .write(to: root.appendingPathComponent("Sources/Core/Label.swift"))
    configuration = try LemmaSwiftConfiguration.parse(
      """
      version = 1
      [[modules]]
      name = "Core"
      sourceRoot = "Sources/Core"
      proofRoot = "Proofs/Core"
      textProfile = "swiftStringASCIIWithoutCRV1"
      """,
      baseDirectory: root
    )
    generator = ProofWorkspaceGenerator(
      configuration: configuration,
      renderer: ClosureDafnyArtifactRenderer { _ in "lemma Label() {}\n" }
    )
  }
}

@Test
func generatedProjectPinsAndRecordsTheVersionedTextProfile() throws {
  let fixture = try TextProfileWorkspaceFixture()
  defer { try? FileManager.default.removeItem(at: fixture.root) }

  let report = try fixture.generator.generate()
  let config = try String(contentsOf: try #require(report.configURLs.first), encoding: .utf8)
  let manifest = try ProofManifest.load(from: report.manifestURL)

  #expect(config.contains("unicode-char = true"))
  #expect(config.contains("# text-profile = swiftStringASCIIWithoutCRV1"))
  #expect(manifest.schemaVersion == 4)
  #expect(manifest.modules.first?.textProfile == .swiftStringASCIIWithoutCRV1)
  #expect(manifest.entries.first?.textProfile == .swiftStringASCIIWithoutCRV1)
  #expect(DfyConfig(textProfile: .swiftStringASCIIWithoutCRV1).unicodeCharacters)
}

@Test
func freshnessRendersTheCurrentDafnyConfigInsteadOfTrustingAStoredHash() throws {
  let fixture = try TextProfileWorkspaceFixture()
  defer { try? FileManager.default.removeItem(at: fixture.root) }
  let report = try fixture.generator.generate()
  let manifest = try ProofManifest.load(from: report.manifestURL)
  let stored = try #require(manifest.modules.first)
  let configURL = try #require(report.configURLs.first)
  let current = try String(contentsOf: configURL, encoding: .utf8)
  let legacy =
    current
    .replacingOccurrences(of: "unicode-char = true\n", with: "")
    .replacingOccurrences(
      of: "# text-profile = swiftStringASCIIWithoutCRV1\n",
      with: ""
    )
  try legacy.write(to: configURL, atomically: true, encoding: .utf8)

  let staleModule = ProofManifestModule(
    moduleName: stored.moduleName,
    integerModel: stored.integerModel,
    textProfile: stored.textProfile,
    supportPath: stored.supportPath,
    supportHash: stored.supportHash,
    configPath: stored.configPath,
    configHash: ProofHashing.text(legacy),
    projectInputs: stored.projectInputs,
    sourceInputs: stored.sourceInputs
  )
  try ProofManifest(
    toolVersion: manifest.toolVersion,
    dafnyVersion: manifest.dafnyVersion,
    modules: [staleModule],
    entries: manifest.entries
  ).write(to: report.manifestURL)

  let freshness = try fixture.generator.freshness()
  #expect(freshness.moduleResults.first?.issues == [.staleConfig])
}

@Test
func proofManifestLoadingRejectsAnUnrecognizedSchema() throws {
  let fixture = try TextProfileWorkspaceFixture()
  defer { try? FileManager.default.removeItem(at: fixture.root) }
  let report = try fixture.generator.generate()
  let current = try String(contentsOf: report.manifestURL, encoding: .utf8)
  let unknown = current.replacingOccurrences(
    of: "\"schemaVersion\" : 4",
    with: "\"schemaVersion\" : 999"
  )
  try unknown.write(to: report.manifestURL, atomically: true, encoding: .utf8)

  #expect(throws: ProofManifestError.self) {
    _ = try ProofManifest.load(from: report.manifestURL)
  }
}

@Test
func filteredGenerationCannotDropRowsFromAnOlderUnreadableManifest() throws {
  let fixture = try TextProfileWorkspaceFixture()
  defer { try? FileManager.default.removeItem(at: fixture.root) }
  let report = try fixture.generator.generate()
  let current = try String(contentsOf: report.manifestURL, encoding: .utf8)
  let withoutProfiles = current.split(separator: "\n", omittingEmptySubsequences: false)
    .filter { !$0.contains("\"textProfile\"") }
    .joined(separator: "\n")
    .replacingOccurrences(of: "\"schemaVersion\" : 4", with: "\"schemaVersion\" : 3")
  try withoutProfiles.write(to: report.manifestURL, atomically: true, encoding: .utf8)

  let filtered = ProofWorkspaceGenerator(
    configuration: fixture.configuration,
    renderer: ClosureDafnyArtifactRenderer { _ in "lemma Label() {}\n" },
    options: ProofGenerationOptions(onlySourcePaths: ["Label.swift"])
  )
  #expect(throws: ProofGenerationError.self) {
    _ = try filtered.regenerate()
  }

  _ = try fixture.generator.regenerate()
  #expect(try ProofManifest.load(from: report.manifestURL).schemaVersion == 4)
}
