// Explicit source selection (LS-44): a module may name its exact Swift files instead of
// walking its whole sourceRoot. These pin the configuration grammar, the fail-closed
// membership rule, and the property the feature exists for — a broken or unrelated Swift
// file beside the selection is never read, by generation or by freshness.

import Foundation
import LemmaSwiftCompiler
import LemmaSwiftWorkspace
import Testing

private func parse(_ moduleBody: String, baseDirectory: URL? = nil) throws
  -> LemmaSwiftConfiguration
{
  try LemmaSwiftConfiguration.parse(
    """
    version = 1
    [[modules]]
    name = "Core"
    sourceRoot = "Sources/Core"
    proofRoot = "Proofs/Core"
    \(moduleBody)
    """,
    baseDirectory: baseDirectory ?? URL(fileURLWithPath: "/workspace")
  )
}

// MARK: - Configuration grammar

@Test
func sourcesListParsesFilesAndSubdirectories() throws {
  let configuration = try parse(#"sources = ["Kernel.swift", "Verified"]"#)
  #expect(configuration.modules.first?.sources == ["Kernel.swift", "Verified"])
}

@Test
func omittedSourcesSelectsTheWholeRoot() throws {
  let configuration = try parse("")
  #expect(configuration.modules.first?.sources == nil)
}

@Test
func malformedSourcesValuesAreRefused() {
  for body in [
    #"sources = "Kernel.swift""#,  // not an array
    #"sources = [Kernel.swift]"#,  // unquoted entry
    #"sources = ["A.swift" "B.swift"]"#,  // missing comma
    #"sources = ["A.swift]"#,  // unterminated string and bracket
    #"sources = []"#,  // selects nothing
    #"sources = ["/etc/Kernel.swift"]"#,  // escapes the root absolutely
    #"sources = ["../Sibling/Kernel.swift"]"#,  // escapes the root relatively
  ] {
    #expect(throws: WorkspaceError.self, Comment(rawValue: body)) {
      try parse(body)
    }
  }
}

// MARK: - Membership is the selection, not the root

@Test
func unselectedFileUnderTheRootBelongsToNoModule() throws {
  let configuration = try parse(#"sources = ["Kernel.swift", "Verified"]"#)
  let root = URL(fileURLWithPath: "/workspace/Sources/Core")
  #expect(
    configuration.module(containing: root.appendingPathComponent("Kernel.swift")) != nil
  )
  #expect(
    configuration.module(containing: root.appendingPathComponent("Verified/Deep/A.swift"))
      != nil
  )
  #expect(
    configuration.module(containing: root.appendingPathComponent("Unrelated.swift")) == nil
  )
}

// MARK: - The property the feature exists for

/// A workspace shaped like the Signal case study: the selection is verifiable, and a
/// neighbouring file under the same root is not even valid Swift. With `sources`, that
/// neighbour must never be read — generation succeeds, proves exactly the selection,
/// and freshness does not depend on the neighbour's content.
@Test
func generationAndFreshnessReadOnlyTheSelection() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let sources = root.appendingPathComponent("Sources/Core")
  try FileManager.default.createDirectory(
    at: sources.appendingPathComponent("Verified"), withIntermediateDirectories: true)
  let broken = sources.appendingPathComponent("Broken.swift")
  try Data("//@ verify\nfunc good() {}\n".utf8)
    .write(to: sources.appendingPathComponent("Kernel.swift"))
  try Data("//@ verify\nfunc extra() {}\n".utf8)
    .write(to: sources.appendingPathComponent("Verified/Extra.swift"))
  try Data("let a = 1 let b = 2\n".utf8).write(to: broken)

  let configuration = try parse(
    #"sources = ["Kernel.swift", "Verified"]"#, baseDirectory: root)
  let renderer = ClosureDafnyArtifactRenderer { unit in
    "// generated for \(unit.relativeSourcePath)\n"
  }
  let workspace = ProofWorkspaceGenerator(configuration: configuration, renderer: renderer)

  let report = try workspace.generate()
  let generatedPaths = report.artifacts.map(\.generatedPath).sorted()
  #expect(
    generatedPaths == ["Proofs/Core/Kernel.dfy.gen", "Proofs/Core/Verified/Extra.dfy.gen"])
  #expect(try workspace.freshness().isFresh)

  // Editing the unselected neighbour changes nothing the module reads.
  try Data("let a = 1 let b = 2 let c = 3\n".utf8).write(to: broken)
  #expect(try workspace.freshness().isFresh)

  // Editing a selected file is what staleness is about.
  try Data("//@ verify\nfunc good2() {}\n".utf8)
    .write(to: sources.appendingPathComponent("Kernel.swift"))
  #expect(try !workspace.freshness().isFresh)
}

@Test
func missingSelectionEntriesFailNamingWhatWasWritten() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  try FileManager.default.createDirectory(
    at: root.appendingPathComponent("Sources/Core"), withIntermediateDirectories: true)

  let configuration = try parse(#"sources = ["Missing.swift"]"#, baseDirectory: root)
  let workspace = ProofWorkspaceGenerator(
    configuration: configuration,
    renderer: ClosureDafnyArtifactRenderer { _ in "" }
  )
  #expect(throws: WorkspaceError.self) { try workspace.generate() }
}
