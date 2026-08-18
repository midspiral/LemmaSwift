import Foundation
import LemmaSwiftWorkspace
import Testing

@Test
func parsesConfigurationAndMirrorsProofPaths() throws {
  let configuration = try LemmaSwiftConfiguration.parse(
    #"""
    version = 1

    [[modules]]
    name = "Core"
    sourceRoot = "example/Sources/Core"
    proofRoot = "Proofs/Core"
    """#,
    baseDirectory: URL(fileURLWithPath: "/repo")
  )

  let paths = try ProofPathMapper().paths(
    for: URL(
      fileURLWithPath:
        "/repo/example/Sources/Core/Features/WordGame/Core/Reducers/WordGameReducer.swift"
    ),
    module: try #require(configuration.modules.first),
    configuration: configuration
  )

  #expect(
    paths.generatedPath
      == "/repo/Proofs/Core/Features/WordGame/Core/Reducers/WordGameReducer.dfy.gen"
  )
  #expect(
    paths.proofPath
      == "/repo/Proofs/Core/Features/WordGame/Core/Reducers/WordGameReducer.dfy"
  )
}

@Test
func rejectsUnknownAndDuplicateConfigurationKeys() {
  #expect(throws: WorkspaceError.self) {
    _ = try LemmaSwiftConfiguration.parse(
      #"""
      version = 1
      [[modules]]
      name = "Core"
      name = "Other"
      sourceRoot = "Sources/Core"
      proofRoot = "Proofs/Core"
      """#,
      baseDirectory: URL(fileURLWithPath: "/repo")
    )
  }

  #expect(throws: WorkspaceError.self) {
    _ = try LemmaSwiftConfiguration.parse(
      #"""
      version = 1
      [[modules]]
      name = "Core"
      sourceRoot = "Sources/Core"
      proofRoot = "Proofs/Core"
      typo = "value"
      """#,
      baseDirectory: URL(fileURLWithPath: "/repo")
    )
  }
}
