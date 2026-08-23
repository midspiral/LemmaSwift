import Foundation
import LemmaSwiftCompiler
import LemmaSwiftWorkspace
import Testing

struct ProofPort: Decodable {
  let id: String
  let lemmaScriptProof: String
  let lemmaScriptDeclaration: String
  let blockSHA256: String
  let swiftProof: String
  let identifierMap: [IdentifierMapping]
  let knownDifferences: [String]
}

@Test
func portedLemmaScriptProofAdditionIsExactAndAdditionsOnly() throws {
  let examplesRoot = repositoryRoot().appending(path: "examples", directoryHint: .isDirectory)
  let ports = try loadPairManifest(below: examplesRoot).proofPorts
  #expect(!ports.isEmpty)
  #expect(Set(ports.map(\.id)).count == ports.count)
  for port in ports {
    try expectExactProofPort(port, below: examplesRoot)
  }
}

private func expectExactProofPort(_ port: ProofPort, below examplesRoot: URL) throws {
  let proofURL = examplesRoot.appending(path: port.swiftProof)
  let proof = try String(contentsOf: proofURL, encoding: .utf8)
  let generated = try String(contentsOf: proofURL.appendingPathExtension("gen"), encoding: .utf8)
  #expect(ProofAdditionsOnly.validate(generated: generated, proof: proof).isValid)
  #expect(!generated.contains(port.lemmaScriptDeclaration))
  #expect(port.identifierMap.allSatisfy { !$0.swiftName.isEmpty && !$0.lemmaScript.isEmpty })
  #expect(!port.knownDifferences.isEmpty)
  #expect(port.lemmaScriptProof.hasPrefix("examples/"))
  let block = try proofPortBlock(port.id, in: proof)
  #expect(block.contains("lemma \(port.lemmaScriptDeclaration)"))
  #expect(SourceDigest.sha256(block) == port.blockSHA256)
}

private func proofPortBlock(_ id: String, in proof: String) throws -> String {
  let lines = proof.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
  let begin = "// BEGIN LemmaScript proof port: \(id)"
  let end = "// END LemmaScript proof port: \(id)"
  guard let first = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == begin })
  else { throw ProofPortFixtureError.missingMarker(begin) }
  guard
    let last = lines[first...].firstIndex(where: {
      $0.trimmingCharacters(in: .whitespaces) == end
    })
  else { throw ProofPortFixtureError.missingMarker(end) }
  return try dedentedPortBlock(lines[(first + 1)..<last])
}

private func dedentedPortBlock(_ lines: ArraySlice<String>) throws -> String {
  let dedented = try lines.map { line in
    guard line.hasPrefix("  ") else { throw ProofPortFixtureError.invalidIndentation(line) }
    return String(line.dropFirst(2))
  }
  return dedented.joined(separator: "\n") + "\n"
}

private enum ProofPortFixtureError: Error {
  case invalidIndentation(String)
  case missingMarker(String)
}
