import Foundation
import LemmaSwiftCompiler
import LemmaSwiftHashing
import Testing

struct ExamplePairManifest: Decodable {
  let schemaVersion: Int
  let lemmaScript: LemmaScriptPin
  let normalization: ComparisonNormalizationPolicy
  let proofPorts: [ProofPort]
  let pairs: [ExamplePair]
}

struct LemmaScriptPin: Decodable {
  let repository: String
  let revision: String
}

struct ComparisonNormalizationPolicy: Decodable {
  let version: Int
  let ignoredDifferences: [String]
}

struct ExamplePair: Decodable {
  let id: String
  let swiftSource: String
  let swiftGenerated: String
  let lemmaScriptSource: String
  let lemmaScriptSourceSHA256: String
  let lemmaScriptGenerated: String
  let lemmaScriptGeneratedSHA256: String
  let identifierMap: [IdentifierMapping]
  let knownDifferences: [String]
  let normalizedComparison: NormalizedComparisonExpectation
}

struct IdentifierMapping: Decodable {
  let swiftName: String
  let lemmaScript: String

  private enum CodingKeys: String, CodingKey {
    case swiftName = "swift"
    case lemmaScript
  }
}

struct NormalizedComparisonExpectation: Decodable {
  let sha256: String
  let swiftTokenCount: Int
  let lemmaScriptTokenCount: Int
  let editDistance: Int
}

@Test
func everyExampleHasAPinnedLemmaScriptPair() throws {
  let examplesRoot = repositoryRoot().appending(path: "examples", directoryHint: .isDirectory)
  let manifest = try loadPairManifest(below: examplesRoot)
  expectManifestMetadata(manifest)
  try expectPairCoverage(manifest.pairs, below: examplesRoot)
  for pair in manifest.pairs {
    try expectPair(pair, below: examplesRoot)
  }
}

private func expectManifestMetadata(_ manifest: ExamplePairManifest) {
  #expect(manifest.schemaVersion == 3)
  #expect(manifest.lemmaScript.repository == "https://github.com/midspiral/LemmaScript.git")
  #expect(isLowercaseHex(manifest.lemmaScript.revision, count: 40))
  #expect(manifest.normalization.version == 2)
  #expect(!manifest.normalization.ignoredDifferences.isEmpty)
}

private func expectPairCoverage(
  _ pairs: [ExamplePair],
  below examplesRoot: URL
) throws {
  let swiftSources = try examplePaths(
    below: examplesRoot,
    directory: "Sources/LemmaSwiftExamples",
    suffix: ".swift"
  )
  let swiftGenerated = try examplePaths(
    below: examplesRoot,
    directory: "Proofs/LemmaSwiftExamples",
    suffix: ".dfy.gen"
  )
  #expect(Set(pairs.map(\.id)).count == pairs.count)
  #expect(Set(pairs.map(\.lemmaScriptSource)).count == pairs.count)
  #expect(Set(pairs.map(\.lemmaScriptGenerated)).count == pairs.count)
  #expect(Set(pairs.map(\.swiftSource)) == swiftSources)
  #expect(Set(pairs.map(\.swiftGenerated)) == swiftGenerated)
}

func repositoryRoot() -> URL {
  URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
}

private func examplePaths(
  below examplesRoot: URL,
  directory: String,
  suffix: String
) throws -> Set<String> {
  let directoryURL = examplesRoot.appending(path: directory, directoryHint: .isDirectory)
  return Set(
    try FileManager.default.contentsOfDirectory(
      at: directoryURL,
      includingPropertiesForKeys: nil
    )
    .filter { $0.lastPathComponent.hasSuffix(suffix) }
    .map { "\(directory)/\($0.lastPathComponent)" }
  )
}

private func expectPair(_ pair: ExamplePair, below examplesRoot: URL) throws {
  expectPairMetadata(pair)
  expectMatchingStems(pair)
  expectFile(pair.swiftSource, existsBelow: examplesRoot)
  expectFile(pair.swiftGenerated, existsBelow: examplesRoot)
  try expectPinnedFile(
    pair.lemmaScriptSource,
    digest: pair.lemmaScriptSourceSHA256,
    below: examplesRoot
  )
  try expectPinnedFile(
    pair.lemmaScriptGenerated,
    digest: pair.lemmaScriptGeneratedSHA256,
    below: examplesRoot
  )
}

private func expectPairMetadata(_ pair: ExamplePair) {
  #expect(pair.identifierMap.allSatisfy { !$0.swiftName.isEmpty })
  #expect(pair.knownDifferences.allSatisfy { !$0.isEmpty })
  #expect(Set(pair.identifierMap.map(\.swiftName)).count == pair.identifierMap.count)
  #expect(pair.identifierMap.allSatisfy { !$0.lemmaScript.isEmpty })
  #expect(isLowercaseHex(pair.normalizedComparison.sha256, count: 64))
  #expect(pair.normalizedComparison.swiftTokenCount >= 0)
  #expect(pair.normalizedComparison.lemmaScriptTokenCount >= 0)
  #expect(pair.normalizedComparison.editDistance >= 0)
}

private func expectMatchingStems(_ pair: ExamplePair) {
  #expect(
    URL(fileURLWithPath: pair.swiftGenerated).lastPathComponent
      == URL(fileURLWithPath: pair.swiftSource).deletingPathExtension().lastPathComponent
      + ".dfy.gen"
  )
  #expect(
    URL(fileURLWithPath: pair.lemmaScriptGenerated).lastPathComponent
      == URL(fileURLWithPath: pair.lemmaScriptSource).deletingPathExtension().lastPathComponent
      + ".dfy.gen"
  )
}

private func expectFile(_ relativePath: String, existsBelow root: URL) {
  #expect(!relativePath.hasPrefix("/"))
  #expect(!relativePath.split(separator: "/").contains(".."))
  #expect(FileManager.default.fileExists(atPath: root.appending(path: relativePath).path))
}

private func expectPinnedFile(
  _ relativePath: String,
  digest expectedDigest: String,
  below root: URL
) throws {
  expectFile(relativePath, existsBelow: root)
  #expect(isLowercaseHex(expectedDigest, count: 64))
  let bytes = try Data(contentsOf: root.appending(path: relativePath))
  #expect(SourceDigest.sha256(bytes: Array(bytes)) == expectedDigest)
}

private func isLowercaseHex(_ value: String, count: Int) -> Bool {
  value.utf8.count == count
    && value.utf8.allSatisfy {
      ($0 >= Character("0").asciiValue! && $0 <= Character("9").asciiValue!)
        || ($0 >= Character("a").asciiValue! && $0 <= Character("f").asciiValue!)
    }
}
