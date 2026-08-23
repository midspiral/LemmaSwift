import Foundation
import LemmaSwiftCompiler
import Testing

private struct ExamplePairManifest: Decodable {
  let schemaVersion: Int
  let lemmaScript: LemmaScriptPin
  let pairs: [ExamplePair]
}

private struct LemmaScriptPin: Decodable {
  let repository: String
  let revision: String
  let commonDifferences: [String]
}

private struct ExamplePair: Decodable {
  let id: String
  let swiftSource: String
  let swiftGenerated: String
  let lemmaScriptSource: String
  let lemmaScriptSourceSHA256: String
  let lemmaScriptGenerated: String
  let lemmaScriptGeneratedSHA256: String
  let identifierMap: [IdentifierMapping]
  let knownDifferences: [String]
}

private struct IdentifierMapping: Decodable {
  let swiftName: String
  let lemmaScript: String

  private enum CodingKeys: String, CodingKey {
    case swiftName = "swift"
    case lemmaScript
  }
}

@Test
func everyExampleHasAPinnedLemmaScriptPair() throws {
  let examplesRoot = repositoryRoot().appending(path: "examples", directoryHint: .isDirectory)
  let manifestURL = examplesRoot.appending(path: "Comparison/pairs.json")
  let manifest = try JSONDecoder().decode(
    ExamplePairManifest.self,
    from: Data(contentsOf: manifestURL)
  )

  #expect(manifest.schemaVersion == 1)
  #expect(manifest.lemmaScript.repository == "https://github.com/midspiral/LemmaScript.git")
  #expect(isLowercaseHex(manifest.lemmaScript.revision, count: 40))
  #expect(!manifest.lemmaScript.commonDifferences.isEmpty)

  let pairIDs = manifest.pairs.map(\.id)
  #expect(Set(pairIDs).count == pairIDs.count)
  #expect(Set(manifest.pairs.map(\.lemmaScriptSource)).count == manifest.pairs.count)
  #expect(Set(manifest.pairs.map(\.lemmaScriptGenerated)).count == manifest.pairs.count)

  let pairedSwiftSources = Set(manifest.pairs.map(\.swiftSource))
  let pairedSwiftGenerated = Set(manifest.pairs.map(\.swiftGenerated))
  let swiftSources = try examplePaths(
    below: examplesRoot.appending(
      path: "Sources/LemmaSwiftExamples",
      directoryHint: .isDirectory
    ),
    relativeToExamples: "Sources/LemmaSwiftExamples",
    suffix: ".swift"
  )
  let swiftGenerated = try examplePaths(
    below: examplesRoot.appending(
      path: "Proofs/LemmaSwiftExamples",
      directoryHint: .isDirectory
    ),
    relativeToExamples: "Proofs/LemmaSwiftExamples",
    suffix: ".dfy.gen"
  )
  #expect(pairedSwiftSources == swiftSources)
  #expect(pairedSwiftGenerated == swiftGenerated)

  for pair in manifest.pairs {
    #expect(!pair.identifierMap.isEmpty)
    #expect(!pair.knownDifferences.isEmpty)
    #expect(Set(pair.identifierMap.map(\.swiftName)).count == pair.identifierMap.count)
    #expect(pair.identifierMap.allSatisfy { !$0.lemmaScript.isEmpty })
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
}

private func repositoryRoot() -> URL {
  URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
}

private func examplePaths(
  below directory: URL,
  relativeToExamples prefix: String,
  suffix: String
) throws -> Set<String> {
  Set(
    try FileManager.default.contentsOfDirectory(
      at: directory,
      includingPropertiesForKeys: nil
    )
    .filter { $0.lastPathComponent.hasSuffix(suffix) }
    .map { "\(prefix)/\($0.lastPathComponent)" }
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
