// Workspace glue tests use a deterministic renderer stub, never a proof claim.
import Foundation

struct TranslationError: Error, CustomStringConvertible {
  let description: String
  init(_ description: String) { self.description = description }
}
struct TranslationInput { let path: String; let source: String }
struct StubModuleInput { let name: String; let path: String; let source: String }
struct SwiftCompilationContext {
  let arguments: [String]
  let workingDirectory: String?
  init(arguments: [String] = [], workingDirectory: String? = nil) {
    self.arguments = arguments
    self.workingDirectory = workingDirectory
  }
}
enum SwiftCompiler {
  static func resolvedContext(_ context: SwiftCompilationContext) throws -> SwiftCompilationContext { context }
  static func resolvedContextArguments(_ context: SwiftCompilationContext) throws -> [String] { context.arguments }
  static func version() throws -> String { "stub renderer; not compiler evidence" }
  static func executable() throws -> URL { URL(fileURLWithPath: "/stub/swiftc") }
}
func translateModule(sources: [TranslationInput], moduleName: String,
  integerModel: String, textProfile: String, context: SwiftCompilationContext = .init(),
  verificationPaths: Set<String>? = nil, stubModules: [StubModuleInput] = []) throws -> [String: String] {
  if sources.contains(where: { $0.source.contains("FAIL_RENDER") }) { throw TranslationError("deliberate render failure") }
  var result = ["__LemmaSwiftSupport.dfy": "// deterministic support\n"]
  for (index, input) in sources.enumerated() {
    if let verificationPaths, !verificationPaths.contains(input.path) { continue }
    let path = URL(fileURLWithPath: input.path).deletingPathExtension().appendingPathExtension("dfy").lastPathComponent
    result[path] = "// \(input.source)\nmethod fixture\(index)()\n{\n  assert true;\n}\n"
  }
  return result
}

@main struct WorkspaceContractTests {
  static func main() throws {
    let root = URL(fileURLWithPath: CommandLine.arguments[1])
    func write(_ path: String, _ text: String) throws {
      let file = root.appendingPathComponent(path)
      try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data(text.utf8).write(to: file)
    }
    func fails(_ body: () throws -> Void) throws {
      do { try body() } catch { return }
      throw TranslationError("Expected a fail-closed result")
    }
    func expect(_ condition: @autoclosure () throws -> Bool) throws {
      guard try condition() else { throw TranslationError("Workspace test expectation failed") }
    }
    let configText = """
      version = 1
      [[modules]]
      name = "Core"
      sourceRoot = "Sources"
      proofRoot = "Proofs/Core"
      sources = ["Selected"]
      """
    try write("lemmaswift.toml", configText)
    try write("Sources/Selected/First.swift", "first")
    try write("Sources/Selected/Second.swift", "second")
    try write("Sources/Excluded.swift", "FAIL_RENDER")
    let config = try WorkspaceConfiguration(url: root.appendingPathComponent("lemmaswift.toml"))
    precondition(config.modules[0].integerModel == "mathematical")
    precondition(config.modules[0].textProfile == "asciiNoCR")
    try expect(try config.sourceURLs(for: config.modules[0]).count == 2)
    let initial = try planWorkspace(config)
    precondition(!FileManager.default.fileExists(atPath: config.manifestURL.path))
    try commitWorkspace(initial.writes, sourceSnapshots: initial.snapshots)
    try expect(try planWorkspace(config).stalePaths.isEmpty)
    let proof = root.appendingPathComponent("Proofs/Core/First.dfy")
    let original = try String(contentsOf: proof, encoding: .utf8)
    try write("Proofs/Core/First.dfy", original + "// authored proof addition\n")
    try expect(try !planWorkspace(config).stalePaths.isEmpty)
    let authored = try planWorkspace(config)
    try commitWorkspace(authored.writes, sourceSnapshots: authored.snapshots)
    try write("Sources/Selected/First.swift", "first changed")
    let changed = try planWorkspace(config)
    precondition(!changed.stalePaths.isEmpty)
    try commitWorkspace(changed.writes, sourceSnapshots: changed.snapshots)
    try expect(try String(contentsOf: proof, encoding: .utf8).hasSuffix("// authored proof addition\n"))
    let manifestBefore = try Data(contentsOf: config.manifestURL)
    try write("Sources/Selected/Second.swift", "FAIL_RENDER")
    try fails { _ = try planWorkspace(config) }
    try expect(try Data(contentsOf: config.manifestURL) == manifestBefore)
    try write("Sources/Selected/Second.swift", "second")
    let planned = try planWorkspace(config)
    try write("Sources/Selected/First.swift", "concurrent source edit")
    try fails { try commitWorkspace(planned.writes, sourceSnapshots: planned.snapshots) }
    try write("Proofs/Core/First.dfy", "// deleted generated obligations\n")
    try fails { _ = try planWorkspace(config) }
    let slot = "lemma proof()\n{\n}\n"
    let supplied = "lemma proof()\n{\n  assert true;\n}\n"
    let merged = try ProofMerge.merge(generated: slot, proof: supplied, replacing: "// new header\n" + slot)
    precondition(merged.contains("  assert true;\n"))
    let pureSlot = "function f_pure(x: int): int\n  requires x >= 0\n"
    let pureSupplied = "function f_pure(x: int): int\n  requires x >= 0\n{\n  x + 1\n}\n"
    let pureMerged = try ProofMerge.merge(generated: pureSlot, proof: pureSupplied, replacing: "// updated\n" + pureSlot)
    precondition(pureMerged.contains("  x + 1\n"))
    let withProofFiles = try parseWorkspaceConfiguration(configText + "\nproofFiles = [\"ExtraProofs.dfy\"]\ntextProfile = \"opaque\"\n")
    precondition(withProofFiles[0].proofFiles == ["ExtraProofs.dfy"] && withProofFiles[0].textProfile == "opaque")
    try fails { _ = try ProofMerge.merge(generated: slot, proof: "/*\n" + slot + "*/\n", replacing: slot) }
    try fails { _ = try parseWorkspaceConfiguration(configText + "\nunknown = \"x\"\n") }
    try fails { _ = try parseWorkspaceConfiguration(configText + "\nname = \"Duplicate\"\n") }
    try fails { _ = try parseWorkspaceConfiguration(configText.replacingOccurrences(of: "[\"Selected\"]", with: "[\"../escape\"]")) }
    let toml = try workspaceProject(paths: ["nested/quote\"/del\u{007f}.dfy"])
    precondition(!toml.contains("\\/") && toml.contains("\\u007f"))
    try write("Dependencies/Module/file.swiftmodule", "first artifact")
    let dependency = root.appendingPathComponent("Dependencies/Module")
    let dependencyHash = try workspaceDependencyHash(dependency)
    try write("Dependencies/Module/added.swiftmodule", "second artifact")
    try expect(try workspaceDependencyHash(dependency) != dependencyHash)
    try FileManager.default.createSymbolicLink(atPath: dependency.appendingPathComponent("loop").path, withDestinationPath: ".")
    try fails { _ = try workspaceDependencyHash(dependency) }
    let firstArtifact = root.appendingPathComponent("Dependencies/Module/file.swiftmodule")
    let secondArtifact = root.appendingPathComponent("Dependencies/Module/added.swiftmodule")
    let alias = root.appendingPathComponent("Dependencies/Alias")
    try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: firstArtifact)
    let aliasHash = try workspaceDependencyHash(alias)
    try FileManager.default.removeItem(at: alias)
    try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: secondArtifact)
    try fails { try commitWorkspace([], sourceSnapshots: [:], dependencySnapshots: [alias: aliasHash]) }
    let inputs = config.dependencyURLs(for: config.modules[0], arguments: ["-Xcc", "-fmodule-file=Named=Dependencies/Module/file.swiftmodule"])
    precondition(inputs.map(\.path) == [firstArtifact.standardizedFileURL.path])
    // Shared sourceRoot is permitted when modules declare pairwise-disjoint sources.
    let sharedDisjoint = """
      version = 1
      [[modules]]
      name = "PartA"
      sourceRoot = "Sources/Selected"
      proofRoot = "Proofs/PartA"
      sources = ["First.swift"]
      [[modules]]
      name = "PartB"
      sourceRoot = "Sources/Selected"
      proofRoot = "Proofs/PartB"
      sources = ["Second.swift"]
      """
    try write("shared-disjoint.toml", sharedDisjoint)
    let sharedConfig = try WorkspaceConfiguration(url: root.appendingPathComponent("shared-disjoint.toml"))
    precondition(sharedConfig.owner(of: root.appendingPathComponent("Sources/Selected/First.swift"))?.name == "PartA")
    precondition(sharedConfig.owner(of: root.appendingPathComponent("Sources/Selected/Second.swift"))?.name == "PartB")
    let sharedOverlap = sharedDisjoint.replacingOccurrences(of: "[\"Second.swift\"]", with: "[\"First.swift\"]")
    try write("shared-overlap.toml", sharedOverlap)
    try fails { _ = try WorkspaceConfiguration(url: root.appendingPathComponent("shared-overlap.toml")) }
    let sharedWildcard = """
      version = 1
      [[modules]]
      name = "PartA"
      sourceRoot = "Sources/Selected"
      proofRoot = "Proofs/PartA"
      sources = ["First.swift"]
      [[modules]]
      name = "PartAll"
      sourceRoot = "Sources/Selected"
      proofRoot = "Proofs/PartAll"
      """
    try write("shared-wildcard.toml", sharedWildcard)
    try fails { _ = try WorkspaceConfiguration(url: root.appendingPathComponent("shared-wildcard.toml")) }
    // Proof root inside sourceRoot is permitted when explicit sources do not overlap proofRoot,
    // and rejected when wildcard discovery or an explicit source overlaps proofRoot.
    let explicitRootDisjoint = """
      version = 1
      [[modules]]
      name = "RootScoped"
      sourceRoot = "."
      proofRoot = "Proofs/RootScoped"
      sources = ["Sources/Selected/First.swift"]
      """
    try write("explicit-root-disjoint.toml", explicitRootDisjoint)
    _ = try WorkspaceConfiguration(url: root.appendingPathComponent("explicit-root-disjoint.toml"))
    let explicitRootOverlap = """
      version = 1
      [[modules]]
      name = "RootOverlap"
      sourceRoot = "."
      proofRoot = "Sources/Selected"
      sources = ["Sources/Selected/First.swift"]
      """
    try write("explicit-root-overlap.toml", explicitRootOverlap)
    try fails { _ = try WorkspaceConfiguration(url: root.appendingPathComponent("explicit-root-overlap.toml")) }
    let wildcardRootOverlap = """
      version = 1
      [[modules]]
      name = "WildcardOverlap"
      sourceRoot = "."
      proofRoot = "Proofs/WildcardOverlap"
      """
    try write("wildcard-root-overlap.toml", wildcardRootOverlap)
    try fails { _ = try WorkspaceConfiguration(url: root.appendingPathComponent("wildcard-root-overlap.toml")) }
    // Multi-line TOML arrays with comments and trailing commas.
    let multilineArrays = """
      version = 1
      [[modules]]
      name = "MultiLine"
      sourceRoot = "Sources"
      proofRoot = "Proofs/MultiLine"
      sources = [
        "Selected/First.swift", # primary file
        "Selected/Second.swift",
      ]
      """
    try write("multiline.toml", multilineArrays)
    let parsedMultiline = try WorkspaceConfiguration(url: root.appendingPathComponent("multiline.toml"))
    try expect(parsedMultiline.modules[0].sources == ["Selected/First.swift", "Selected/Second.swift"])
    let unterminatedArray = """
      version = 1
      [[modules]]
      name = "Broken"
      sourceRoot = "Sources"
      proofRoot = "Proofs/Broken"
      sources = [
        "Selected/First.swift"
      """
    try write("unterminated.toml", unterminatedArray)
    try fails { _ = try WorkspaceConfiguration(url: root.appendingPathComponent("unterminated.toml")) }

    // SI-23 (1): standalone proofFiles are snapshotted against mid-verification TOCTOU edits.
    let pfRoot = root.appendingPathComponent("si23-prooffiles")
    let pfConfigURL = pfRoot.appendingPathComponent("lemmaswift.toml")
    try write("si23-prooffiles/Sources/A.swift", "a")
    try write("si23-prooffiles/Proofs/Mod/Extra.dfy", "lemma Helper() {}\n")
    try write("si23-prooffiles/lemmaswift.toml", """
      version = 1
      [[modules]]
      name = "Mod"
      sourceRoot = "Sources"
      proofRoot = "Proofs/Mod"
      proofFiles = ["Extra.dfy"]
      """)
    let pfConfig = try WorkspaceConfiguration(url: pfConfigURL)
    let pfPlan = try planWorkspace(pfConfig)
    try write("si23-prooffiles/Proofs/Mod/Extra.dfy", "lemma Helper() { assume {:axiom} false; }\n")
    try fails { try commitWorkspace(pfPlan.writes, sourceSnapshots: pfPlan.snapshots, dependencySnapshots: pfPlan.dependencySnapshots) }

    // SI-23 (2): partial-selection plan does not advance configurationHash when unselected module config changed.
    let partRoot = root.appendingPathComponent("si23-partial")
    let partConfigURL = partRoot.appendingPathComponent("lemmaswift.toml")
    try write("si23-partial/Sources/A/One.swift", "one")
    try write("si23-partial/Sources/B/Two.swift", "two")
    try write("si23-partial/lemmaswift.toml", """
      version = 1
      [[modules]]
      name = "ModA"
      sourceRoot = "Sources/A"
      proofRoot = "Proofs/ModA"
      [[modules]]
      name = "ModB"
      sourceRoot = "Sources/B"
      proofRoot = "Proofs/ModB"
      """)
    let partConfig1 = try WorkspaceConfiguration(url: partConfigURL)
    let fullPlan = try planWorkspace(partConfig1)
    try commitWorkspace(fullPlan.writes, sourceSnapshots: fullPlan.snapshots)
    try write("si23-partial/lemmaswift.toml", """
      version = 1
      [[modules]]
      name = "ModA"
      sourceRoot = "Sources/A"
      proofRoot = "Proofs/ModA"
      [[modules]]
      name = "ModB"
      sourceRoot = "Sources/B"
      proofRoot = "Proofs/ModB"
      integerModel = "swiftChecked"
      """)
    let partConfig2 = try WorkspaceConfiguration(url: partConfigURL)
    let partialPlan = try planWorkspace(partConfig2, selecting: ["ModA"])
    try commitWorkspace(partialPlan.writes, sourceSnapshots: partialPlan.snapshots)
    let partialManifest = try JSONDecoder().decode(WorkspaceManifest.self, from: Data(contentsOf: partConfig2.manifestURL))
    try expect(partialManifest.configurationHash != workspaceHash(partConfig2.contents))
    try expect(!(try planWorkspace(partConfig2).stalePaths.isEmpty))

    // SI-23 (3): dependencyURLs tracks -resource-dir and Clang -Xcc path flags.
    let depURLs = partConfig1.dependencyURLs(for: partConfig1.modules[0], arguments: [
      "-resource-dir", "res",
      "-Xcc", "-include", "-Xcc", "inc.h",
      "-Xcc", "-imacros=mac.h",
      "-Xcc", "-iframework", "-Xcc", "fw",
    ])
    let depNames = Set(depURLs.map(\.lastPathComponent))
    try expect(depNames.isSuperset(of: ["res", "inc.h", "mac.h", "fw"]))

    // SI-23 (4): unverified (regen / --emit-only) manifest is flagged stale by verified freshness check.
    let unverifiedPlan = try planWorkspace(partConfig2, verified: false)
    try commitWorkspace(unverifiedPlan.writes, sourceSnapshots: unverifiedPlan.snapshots)
    try expect(!(try planWorkspace(partConfig2, verified: true).stalePaths.isEmpty))
    let verifiedPlan = try planWorkspace(partConfig2, verified: true)
    try commitWorkspace(verifiedPlan.writes, sourceSnapshots: verifiedPlan.snapshots)
    try expect(try planWorkspace(partConfig2, verified: true).stalePaths.isEmpty)

    print("Workspace contract tests passed: selection, defaults, fresh rendering, merge, freshness, atomic planning, concurrent edit guards.")
  }
}
