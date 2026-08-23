// The property `check` depends on: after a contract changes, the file the prover reads must
// carry the NEW obligations. Regression test for a real defect — `check` used to call
// generate(), which preserves an existing proof verbatim, so a changed contract left the old
// obligations in the .dfy and Dafny happily certified the previous contract.

import Foundation
import LemmaSwiftWorkspace
import Testing

private struct Workspace {
  let root: URL
  let configuration: LemmaSwiftConfiguration
  var proofURL: URL { root.appendingPathComponent("Proofs/Core/Score.dfy") }

  init() throws {
    root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(
      at: root.appendingPathComponent("Sources/Core"), withIntermediateDirectories: true
    )
    try Data("//@ verify\nfunc score() {}\n".utf8)
      .write(to: root.appendingPathComponent("Sources/Core/Score.swift"))
    configuration = try LemmaSwiftConfiguration.parse(
      #"""
      version = 1
      [[modules]]
      name = "Core"
      sourceRoot = "Sources/Core"
      proofRoot = "Proofs/Core"
      """#,
      baseDirectory: root
    )
  }

  func generator(emitting text: String) -> ProofWorkspaceGenerator {
    ProofWorkspaceGenerator(
      configuration: configuration,
      renderer: ClosureDafnyArtifactRenderer { _ in text }
    )
  }
}

@Test
func aChangedContractReachesTheFileTheProverReads() throws {
  let workspace = try Workspace()
  defer { try? FileManager.default.removeItem(at: workspace.root) }

  _ = try workspace.generator(emitting: "lemma Score()\n  ensures true\n{\n}\n").generate()

  // The author adds a proof of their own, which must survive what follows.
  let withAddition =
    try String(contentsOf: workspace.proofURL, encoding: .utf8)
    + "\n// hand-written\nlemma Extra() {}\n"
  try withAddition.write(to: workspace.proofURL, atomically: true, encoding: .utf8)

  // The contract changes: the emitted text now carries an obligation it did not before.
  let changed = workspace.generator(
    emitting: "lemma Score()\n  ensures true\n  ensures 1 <= 2\n{\n}\n")
  _ = try changed.regenerate()

  let proof = try String(contentsOf: workspace.proofURL, encoding: .utf8)
  #expect(proof.contains("ensures 1 <= 2"), "the new obligation must reach the verified proof")
  #expect(proof.contains("hand-written"), "the author's addition must survive regeneration")
}

@Test
func generateLeavesAnExistingProofAloneSoCheckMustRegenerate() throws {
  let workspace = try Workspace()
  defer { try? FileManager.default.removeItem(at: workspace.root) }

  _ = try workspace.generator(emitting: "lemma Score()\n  ensures true\n{\n}\n").generate()

  // generate() is the no-clobber path and deliberately does NOT carry new text forward.
  // Pinned so nobody "simplifies" check back onto it: that is exactly the defect this
  // pair of tests exists to prevent.
  let changed = workspace.generator(
    emitting: "lemma Score()\n  ensures true\n  ensures 1 <= 2\n{\n}\n")
  _ = try changed.generate()

  let proof = try String(contentsOf: workspace.proofURL, encoding: .utf8)
  #expect(!proof.contains("ensures 1 <= 2"))
}

@Test
func regeneratingTwiceChangesNothingTheSecondTime() throws {
  let workspace = try Workspace()
  defer { try? FileManager.default.removeItem(at: workspace.root) }
  let generator = workspace.generator(emitting: "lemma Score()\n  ensures true\n{\n}\n")

  _ = try generator.generate()
  let seeded = try String(contentsOf: workspace.proofURL, encoding: .utf8)

  // A trailing newline used to survive splitting as an empty line, be re-emitted, and gain another
  // newline after it — so every run grew the proof and a workspace could never be clean twice.
  _ = try generator.regenerate()
  let once = try String(contentsOf: workspace.proofURL, encoding: .utf8)
  _ = try generator.regenerate()
  let twice = try String(contentsOf: workspace.proofURL, encoding: .utf8)

  #expect(seeded == once)
  #expect(once == twice)
}

@Test
func aHandWrittenAdditionSurvivesRepeatedRegenerationExactlyOnce() throws {
  let workspace = try Workspace()
  defer { try? FileManager.default.removeItem(at: workspace.root) }
  let generator = workspace.generator(emitting: "lemma Score()\n  ensures true\n{\n}\n")
  _ = try generator.generate()

  let withAddition =
    try String(contentsOf: workspace.proofURL, encoding: .utf8)
    + "\nlemma Hand() {}\n"
  try withAddition.write(to: workspace.proofURL, atomically: true, encoding: .utf8)

  _ = try generator.regenerate()
  _ = try generator.regenerate()

  let proof = try String(contentsOf: workspace.proofURL, encoding: .utf8)
  #expect(proof.components(separatedBy: "lemma Hand()").count - 1 == 1)
}

@Test
func unchangedGeneratedTextPreservesProofInsideAnEmptyBodyVerbatim() throws {
  let generated = """
    function Score(): int
    {
    }
    """
  let proof = """
    function Score(): int
    {
      1
    }
    """

  let merged = try ProofAdditionsOnly.merge(
    oldGenerated: generated,
    oldProof: proof,
    newGenerated: generated
  )
  #expect(merged == proof)
}

@Test
func changedFileHeaderPreservesProofInsideTheSameEmptyDeclarationBody() throws {
  let oldGenerated = """
    // Source: Score.swift (old-digest)

    function Score(value: int): int
      requires value >= 0
    {
    }
    """
  let oldProof = """
    // Source: Score.swift (old-digest)

    function Score(value: int): int
      requires value >= 0
    {
      value + 1
    }
    """
  let newGenerated = """
    // Source: Score.swift (new-digest)

    function Score(value: int): int
      requires value >= 0
    {
    }
    """

  let merged = try ProofAdditionsOnly.merge(
    oldGenerated: oldGenerated,
    oldProof: oldProof,
    newGenerated: newGenerated
  )
  #expect(merged.contains("{\n  value + 1\n}"))
  #expect(merged.contains("new-digest"))
  #expect(!merged.contains("old-digest"))
  #expect(ProofAdditionsOnly.validate(generated: newGenerated, proof: merged).isValid)
}

@Test
func regenerationUnwrapsLegacyFileModulesWithoutLosingProofAdditions() throws {
  let oldGenerated = """
    // Generated

    module Core_Score {
      function Score(): int {
        1
      }
    }
    """
  let oldProof = """
    // Generated

    module Core_Score {
      function Score(): int {
        1
      }

      lemma HandWritten() {
        assert Score() == 1;
      }
    }
    """
  let newGenerated = """
    // Generated

    function Score(): int {
      1
    }
    """

  let merged = try ProofAdditionsOnly.merge(
    oldGenerated: oldGenerated,
    oldProof: oldProof,
    newGenerated: newGenerated
  )
  #expect(!merged.contains("module Core_Score"))
  #expect(merged.contains("lemma HandWritten()"))
  #expect(ProofAdditionsOnly.validate(generated: newGenerated, proof: merged).isValid)
}

@Test
func legacySuffixIsSplicedExactlyOnceWhenTheNewArtifactIsLonger() throws {
  let oldGenerated = """
    module Core_Score {
      function Score(): int {
        1
      }
    }
    """
  let oldProof = """
    module Core_Score {
      function Score(): int {
        1
      }

      lemma HandWritten() {
        assert Score() == 1;
      }
    }
    """
  let newGenerated = """
    function Score(): int {
      1
    }

    lemma GeneratedCompanion()
      ensures Score() == 1
    {
    }
    """

  let merged = try ProofAdditionsOnly.merge(
    oldGenerated: oldGenerated,
    oldProof: oldProof,
    newGenerated: newGenerated
  )
  #expect(merged.components(separatedBy: "lemma HandWritten()").count - 1 == 1)
  #expect(merged.hasSuffix("}\n"))
  #expect(ProofAdditionsOnly.validate(generated: newGenerated, proof: merged).isValid)
}

@Test
func legacyInlineAdditionsFollowNearbyLinesWhenSharedSupportMovesOutOfFile() throws {
  let oldGenerated = """
    module Core_Score {
      function GeneratedSupport(value: int): int {
        value
      }

      method Score(left: int, right: int) returns (result: int) {
        var index := 0;
        var value := GeneratedSupport(left + right);
        result := value;
      }
    }
    """
  let oldProof = """
    module Core_Score {
      import opened Std.Arithmetic.DivMod

      function GeneratedSupport(value: int): int {
        value
      }

      method Score(left: int, right: int) returns (result: int) {
        var index := 0;
        PreserveIndex(index);
        var value := GeneratedSupport(left + right);
        result := value;
      }

      lemma PreserveIndex(index: int)
        requires index == 0
        ensures index <= 1
      {
      }
    }
    """
  let newGenerated = """
    method Score(left: int, right: int) returns (result: int) {
      var index := 0;
      var value := left + right;
      assert value == left + right;
      result := value;
    }
    """

  let merged = try ProofAdditionsOnly.merge(
    oldGenerated: oldGenerated,
    oldProof: oldProof,
    newGenerated: newGenerated
  )
  #expect(merged.hasPrefix("import opened Std.Arithmetic.DivMod\n"))
  #expect(merged.contains("var index := 0;\n  PreserveIndex(index);\n  var value"))
  #expect(merged.components(separatedBy: "lemma PreserveIndex").count - 1 == 1)
  #expect(ProofAdditionsOnly.validate(generated: newGenerated, proof: merged).isValid)
}

@Test
func regenerationFailsClosedWhenBothAdjacentGeneratedAnchorsChanged() {
  let oldGenerated = """
    function Score(left: int, right: int): int {
      AddInt64(left, right)
    }
    """
  let oldProof = """
    function Score(left: int, right: int): int {
      EstablishBounds(left, right);
      AddInt64(left, right)
    }
    """
  let newGenerated = """
    method Score(left: int, right: int) returns (result: int) {
      result := left + right;
    }
    """

  #expect(throws: ProofGenerationError.self) {
    try ProofAdditionsOnly.merge(
      oldGenerated: oldGenerated,
      oldProof: oldProof,
      newGenerated: newGenerated
    )
  }
}
