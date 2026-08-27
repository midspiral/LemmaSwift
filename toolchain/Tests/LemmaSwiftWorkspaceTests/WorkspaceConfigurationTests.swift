// lemmaswift.toml: how a module's roots parse, the proof paths they imply, and the
// keys the loader refuses. Configuration is read before the pipeline runs, so a bad
// key has to fail here rather than halfway through render.

import Foundation
import LemmaSwiftCompiler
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

  #expect(configuration.modules.first?.integerModel == .mathematical)
  #expect(configuration.modules.first?.textProfile == .swiftStringASCIIWithoutCRV1)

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
func parsesAnExplicitCheckedIntegerModel() throws {
  let configuration = try LemmaSwiftConfiguration.parse(
    #"""
    version = 1

    [[modules]]
    name = "Core"
    sourceRoot = "Sources/Core"
    proofRoot = "Proofs/Core"
    integerModel = "swiftChecked"
    textProfile = "swiftStringASCIIWithoutCRV1"
    """#,
    baseDirectory: URL(fileURLWithPath: "/repo")
  )

  #expect(configuration.modules.first?.integerModel == .swiftChecked)
  #expect(configuration.modules.first?.textProfile == .swiftStringASCIIWithoutCRV1)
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

  #expect(throws: WorkspaceError.self) {
    _ = try LemmaSwiftConfiguration.parse(
      #"""
      version = 1
      [[modules]]
      name = "Core"
      sourceRoot = "Sources/Core"
      proofRoot = "Proofs/Core"
      integerModel = "unchecked"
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
      textProfile = "unversionedUnicode"
      """#,
      baseDirectory: URL(fileURLWithPath: "/repo")
    )
  }
}
