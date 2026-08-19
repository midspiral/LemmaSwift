import Foundation
import LemmaSwiftCompiler
import LemmaSwiftSwiftFrontend
import LemmaSwiftWorkspace
import Testing

@Test
func extractsAFileThroughTheWorkspacePort() throws {
  let directory = FileManager.default.temporaryDirectory
    .appendingPathComponent("lemmaswift-e2e-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: directory) }

  let sourceURL = directory.appendingPathComponent("Example.swift")
  try #"""
  //@ verify
  //@ ensures \result === value
  func identity(_ value: Int) -> Int { value }
  """#.write(to: sourceURL, atomically: true, encoding: .utf8)

  let bundle = try Workspace().extract(
    paths: [sourceURL.path],
    configuration: nil,
    fallbackModuleName: "Core",
    frontend: SwiftSourceFrontend()
  )

  #expect(bundle.files.count == 1)
  #expect(bundle.files[0].declarations.contains { $0.selection == .selected })
  #expect(!bundle.files[0].hasErrors)
}

@Test
func usesConfigurationRelativePathsForReproducibleIR() throws {
  let directory = FileManager.default.temporaryDirectory
    .appendingPathComponent("lemmaswift-paths-\(UUID().uuidString)")
  let sourceRoot = directory.appendingPathComponent("Sources/Core")
  try FileManager.default.createDirectory(at: sourceRoot, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: directory) }

  let sourceURL = sourceRoot.appendingPathComponent("Identity.swift")
  try "func identity(_ value: Int) -> Int { value }"
    .write(to: sourceURL, atomically: true, encoding: .utf8)
  let configuration = try LemmaSwiftConfiguration.parse(
    #"""
    version = 1
    [[modules]]
    name = "Core"
    sourceRoot = "Sources/Core"
    proofRoot = "Proofs/Core"
    """#,
    baseDirectory: directory
  )

  let bundle = try Workspace().extract(
    paths: [sourceURL.path],
    configuration: configuration,
    fallbackModuleName: nil,
    frontend: SwiftSourceFrontend()
  )

  #expect(bundle.files[0].sourcePath == "Sources/Core/Identity.swift")
  #expect(bundle.files[0].moduleName == "Core")
  #expect(bundle.files[0].declarations[0].span.file == "Sources/Core/Identity.swift")
}

@Test
func rejectsExplicitNonSwiftInputsAndConfiguredFilesOutsideModules() throws {
  let directory = FileManager.default.temporaryDirectory
    .appendingPathComponent("lemmaswift-boundary-\(UUID().uuidString)")
  let sourceRoot = directory.appendingPathComponent("Sources/Core")
  try FileManager.default.createDirectory(at: sourceRoot, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: directory) }

  let textURL = directory.appendingPathComponent("NotSwift.txt")
  try "not Swift".write(to: textURL, atomically: true, encoding: .utf8)
  #expect(throws: WorkspaceError.unsupportedSourcePath(textURL.path)) {
    _ = try Workspace().discoverSwiftFiles(at: [textURL.path])
  }

  let outsideSourceURL = directory.appendingPathComponent("Outside.swift")
  try "func outside() {}".write(to: outsideSourceURL, atomically: true, encoding: .utf8)
  let configuration = try LemmaSwiftConfiguration.parse(
    #"""
    version = 1
    [[modules]]
    name = "Core"
    sourceRoot = "Sources/Core"
    proofRoot = "Proofs/Core"
    """#,
    baseDirectory: directory
  )

  #expect(throws: WorkspaceError.sourceOutsideModule(outsideSourceURL.path)) {
    _ = try Workspace().extract(
      paths: [outsideSourceURL.path],
      configuration: configuration,
      fallbackModuleName: nil,
      frontend: SwiftSourceFrontend()
    )
  }
}
