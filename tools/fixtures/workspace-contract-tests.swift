// Workspace glue tests use a deterministic renderer stub, never a proof claim.
import Foundation

struct TranslationError: Error, CustomStringConvertible {
  let description: String
  init(_ description: String) { self.description = description }
}
func runDafnyProcess(arguments: [String], directory: URL) throws -> (exitCode: Int32, terminatedNormally: Bool, output: String) {
  throw TranslationError("stub dafny process; not invoked in workspace contract tests")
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
    precondition(config.modules[0].integerModel == "swiftChecked")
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
      integerModel = "mathematical"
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

    // SI-22: Comprehensive ProofAdditions & proofFiles soundness unit tests.
    func paAccepts(_ gen: String, _ proof: String, _ label: String = "") throws {
      let v = ProofAdditions.violations(generated: gen, proof: proof, proofName: "file.dfy")
      guard v.isEmpty else {
        throw TranslationError("Expected proof additions to be accepted (\(label)), got:\n" + v.joined(separator: "\n"))
      }
    }
    func paRejects(_ gen: String, _ proof: String, matching pattern: String, _ label: String = "") throws {
      let v = ProofAdditions.violations(generated: gen, proof: proof, proofName: "file.dfy")
      guard !v.isEmpty else {
        throw TranslationError("Expected proof additions to be rejected (\(label))")
      }
      let joined = v.joined(separator: "\n")
      guard joined.contains(pattern) else {
        throw TranslationError("Expected rejection matching '\(pattern)' (\(label)), got:\n\(joined)")
      }
    }
    func insertAfter(_ text: String, _ anchor: String, _ added: String) -> String {
      let range = text.range(of: anchor)!
      let lineEnd = text[range.upperBound...].firstIndex(of: "\n")!
      let after = text.index(after: lineEnd)
      return String(text[..<after]) + added + String(text[after...])
    }

    let sampleMethod = [
      "method increment(c: int) returns (r: int)",
      "  requires c >= 0",
      "  ensures r > c",
      "{",
      "  r := c + 1;",
      "}",
      "",
    ].joined(separator: "\n")
    let sampleLemma = [
      "lemma increment_ensures(c: int)",
      "  requires c >= 0",
      "  ensures c + 1 > c",
      "{",
      "}",
      "",
    ].joined(separator: "\n")
    let sampleFn = [
      "function double(x: int): int",
      "  requires x >= 0",
      "{",
      "  x * 2",
      "}",
      "",
    ].joined(separator: "\n")
    let sampleByMethod = [
      "function inc(x: int): int",
      "  requires x >= 0",
      "{",
      "  x + 1",
      "}",
      "by method {",
      "  return x + 1;",
      "}",
      "",
    ].joined(separator: "\n")

    // 1. Forbidden verification-bypass constructs
    try paRejects(sampleMethod, insertAfter(sampleMethod, "r := c + 1;", "  assume r > 0;\n"), matching: "assume", "assume in body")
    try paRejects(sampleLemma, insertAfter(sampleLemma, "ensures c + 1 > c\n{", "  assume {:axiom} false;\n"), matching: "assume", "assume axiom")
    try paRejects(sampleLemma, sampleLemma + "lemma {:axiom} Cheat()\n  ensures false\n", matching: "{:axiom}", "axiom lemma")
    try paRejects(sampleLemma, sampleLemma + "@Axiom\nlemma Cheat()\n  ensures false\n", matching: "@Axiom", "@Axiom")
    try paRejects(sampleLemma, sampleLemma + "lemma {:verify false} Skip()\n  ensures false\n{ }\n", matching: "{:verify", "verify false")
    try paRejects(sampleLemma, sampleLemma + "lemma {:verify (false)} Skip()\n  ensures false\n{ }\n", matching: "{:verify", "verify (false)")
    try paRejects(sampleLemma, sampleLemma + "lemma {:only} Focus() { }\n", matching: "{:only}", "{:only}")
    try paRejects(sampleLemma, "@VerifyOnly\n" + sampleLemma, matching: "@VerifyOnly", "@VerifyOnly")
    try paRejects(sampleMethod, insertAfter(sampleMethod, "r := c + 1;", "  assert {:only} true;\n"), matching: "{:only}", "assert {:only}")
    try paRejects(sampleLemma, sampleLemma + "method {:extern} Cheat()\n  ensures false\n", matching: "{:extern}", "{:extern}")
    try paRejects(sampleMethod, insertAfter(sampleMethod, "r := c + 1;", "  expect false;\n"), matching: "expect", "expect")
    try paRejects(sampleMethod, insertAfter(sampleMethod, "ensures r > c", "  decreases *\n"), matching: "decreases *", "decreases *")
    try paRejects(sampleLemma, sampleLemma + "include \"cheat.dfy\"\n", matching: "include", "include directive")
    try paRejects("", "include \"cheat.dfy\"\nlemma Helper() {}\n", matching: "include", "proofFiles include")
    try paRejects("", "lemma Cheat()\n  ensures false\n{\n  assume false;\n}\n", matching: "assume", "proofFiles assume")
    try paRejects("", "lemma BodylessCheat()\n  ensures false\n", matching: "bodyless", "proofFiles bodyless lemma")

    // 2. Generated trusted lines stay allowed, but cannot be duplicated into shadowing scopes
    let trustedGen = "function {:axiom} ext(x: int): int\n\nmethod M(t: string) returns (r: int)\n{\n  var c: string := *;\n  assume {:axiom} (|c| <= |t|);\n  return |c|;\n}\n"
    try paAccepts(trustedGen, trustedGen, "generated axiom and assume allowed")
    try paAccepts(trustedGen, insertAfter(trustedGen, "assume {:axiom}", "  assert |c| <= |t|;\n"), "assert after generated assume")
    let shadowedTrusted = trustedGen.replacingOccurrences(
      of: "  assume {:axiom} (|c| <= |t|);\n",
      with: "  if true { var c: string := \"\";\n  assume {:axiom} (|c| <= |t|);\n  }\n  /*\n  assume {:axiom} (|c| <= |t|);\n  */\n"
    )
    try paRejects(trustedGen, shadowedTrusted, matching: "repeat a generated assume", "duplicate generated assume")

    // 3. Lexical accuracy (comments, strings, verbatim strings, char literals, Dafny ?/' identifiers)
    try paAccepts(sampleMethod, insertAfter(sampleMethod, "r := c + 1;", "  // assume false; {:axiom} requires false {\n"), "line comment")
    try paAccepts(sampleMethod, insertAfter(sampleMethod, "r := c + 1;", "  /* assume false; {:axiom} } */\n"), "block comment")
    try paAccepts(sampleMethod, insertAfter(sampleMethod, "r := c + 1;", "  /* outer /* assume false; */ still {:axiom} comment } */\n"), "nested block comment")
    try paAccepts(sampleMethod, insertAfter(sampleMethod, "r := c + 1;", "  ghost var s := \"assume false; {:axiom} } {\";\n"), "string literal")
    try paAccepts(sampleMethod, insertAfter(sampleMethod, "r := c + 1;", "  ghost var s := @\"assume \"\"{:axiom}\"\" }\n  requires {\";\n"), "verbatim string")
    try paAccepts(sampleMethod, insertAfter(sampleMethod, "r := c + 1;", "  ghost var a, b, d := '{', '}', '\\'';\n"), "char literals")
    try paAccepts(sampleMethod, insertAfter(sampleMethod, "r := c + 1;", "  ghost var ?assume, 'assume := 1, 2;\n"), "dafny ?/' identifiers")
    try expect(ProofAdditions.lex("?'a' ?x 'y ?'\"'").map(\.text) == ["?'a'", "?x", "'y", "?'", "\"\""])

    // 4. Non-\n line breaks and comment/string hiding of generated lines
    try paRejects(sampleMethod, insertAfter(sampleMethod, "r := c + 1;", "  // note\r  assume false;\n"), matching: "line breaks", "CR in comment")
    try paRejects(sampleMethod, insertAfter(sampleMethod, "r := c + 1;", "  // note\u{2028}  assume false;\n"), matching: "line breaks", "U+2028")
    try paRejects(sampleMethod, insertAfter(sampleMethod, "r := c + 1;", "  // note\u{2029}  assume false;\n"), matching: "line breaks", "U+2029")
    try paRejects(sampleMethod, insertAfter(insertAfter(sampleMethod, "requires c >= 0", "/*\n"), "ensures r > c", "*/\n"), matching: "changes how this generated line is read", "block comment hiding")
    try paRejects(sampleMethod, insertAfter(insertAfter(sampleMethod, "requires c >= 0", "  var s := @\"\n"), "ensures r > c", "\";\n"), matching: "changes how this generated line is read", "verbatim string hiding")

    // 5. Generated header integrity
    try paRejects(sampleMethod, insertAfter(sampleMethod, "requires c >= 0", "  requires c < 100\n"), matching: "requires", "added requires")
    try paRejects(sampleMethod, insertAfter(sampleMethod, "ensures r > c", "  requires false\n"), matching: "requires", "added requires after ensures")
    try paRejects(sampleMethod, insertAfter(sampleMethod, "ensures r > c", "  modifies {}\n  requires false\n"), matching: "requires", "requires after modifies {}")
    try paRejects(sampleMethod, insertAfter(sampleMethod, "requires c >= 0", "  && false\n"), matching: "extend a generated", "extend requires")
    try paRejects(sampleMethod, insertAfter(sampleMethod, "ensures r > c", "  || true\n"), matching: "extend a generated", "extend ensures")
    let multiClause = "method M(x: int) returns (r: int)\n  ensures x > 0\n  ==> r > 0\n{\n  r := x;\n}\n"
    try paRejects(multiClause, insertAfter(multiClause, "ensures x > 0", "  ensures true\n"), matching: "splits a generated", "split clause")

    // 6. SI-22 extra hardening: bodyless authored callables, body wrapping, early exit, bare assignment, shadowing, function body tampering
    try paRejects(sampleLemma, sampleLemma + "lemma Cheat()\n  ensures false\n", matching: "bodyless", "bodyless authored lemma")
    try paRejects(sampleLemma, sampleLemma + "lemma Cheat()\n  ensures false\nlemma Ok() {}\n", matching: "bodyless", "bodyless authored lemma before next decl")
    try paRejects(sampleMethod, insertAfter(insertAfter(sampleMethod, "{", "  if false {\n"), "r := c + 1;", "  }\n"), matching: "balanced braces", "if false wrapping")
    try paRejects(sampleMethod, insertAfter(sampleMethod, "{", "  return;\n"), matching: "return", "early return in method")
    try paRejects(sampleMethod, insertAfter(sampleMethod, "{", "  if true { return; }\n"), matching: "return", "nested early return in method")
    try paRejects(sampleByMethod, insertAfter(sampleByMethod, "by method {", "  return 0;\n"), matching: "return", "early return in by method")
    try paRejects(sampleMethod, insertAfter(sampleMethod, "r := c + 1;", "  r := 999;\n"), matching: "assignments to existing variables", "forged result assignment")
    try paRejects(sampleMethod, insertAfter(sampleMethod, "r := c + 1;", "  if true { r := 999; }\n"), matching: "assignments to existing variables", "nested forged result assignment")
    try paRejects(sampleMethod, insertAfter(sampleMethod, "r := c + 1;", "  r :| r > c;\n"), matching: "assignments to existing variables", "assign-such-that result")
    try paRejects(sampleMethod, insertAfter(sampleMethod, "{", "  ghost var c := 0;\n"), matching: "shadows a generated identifier", "shadowing generated variable")
    try paRejects(sampleFn, insertAfter(sampleFn, "{", "  if false then 0 else\n"), matching: "complete statements", "prefix generated function expr")
    try paRejects(sampleFn, insertAfter(sampleFn, "x * 2", "  + 1\n"), matching: "after or modify the generated expression", "suffix generated function expr")

    // 7. Legitimate proof additions stay accepted
    try paAccepts(sampleMethod, insertAfter(sampleMethod, "ensures r > c", "  modifies {}\n  ensures r == c + 1\n  decreases c\n"), "allowed header clauses")
    try paAccepts(sampleMethod, insertAfter(sampleMethod, "r := c + 1;", "  assert r == c + 1 by {\n    var c := 0;\n    assert c == 0;\n  }\n  ghost var step: map<int, int> := map[];\n  calc { r; == c + 1; > c; }\n"), "assert by block with inner var and generic ghost var")
    try paAccepts(sampleFn, insertAfter(sampleFn, "{", "  assert x >= 0;\n"), "assert prefix in generated function body")
    try paAccepts(sampleLemma, sampleLemma + "lemma {:verify true} Helper(x: int)\n  requires x >= 0\n  ensures x >= 0\n{\n  if x > 0 { Helper(x - 1); }\n}\n", "helper lemma with requires and {:verify true}")
    try paAccepts(pureSlot, pureSupplied, "supplied body for generated bodyless _pure")

    // 8. __LemmaSwiftSupport.dfy hand edits are rejected by planWorkspace
    try write("Proofs/Core/__LemmaSwiftSupport.dfy", "// deterministic support\nlemma {:axiom} Sneaky() ensures false\n")
    try fails { _ = try planWorkspace(config) }

    // 9. Config/CLI hygiene: proofFiles reports proofRoot, symlinked owner/selection resolves, inapplicable flags rejected
    try write("bad-proof-files/lemmaswift.toml", """
      version = 1
      [[modules]]
      name = "BadProof"
      sourceRoot = "Sources"
      proofRoot = "Proofs"
      proofFiles = ["../escape.dfy"]
      """)
    do {
      _ = try WorkspaceConfiguration(url: root.appendingPathComponent("bad-proof-files/lemmaswift.toml"))
      throw TranslationError("Expected proofFiles outside proofRoot to fail")
    } catch let error as TranslationError {
      try expect(error.description.contains("inside proofRoot"))
    }
    let symlinkRoot = root.appendingPathComponent("symlink-root")
    try FileManager.default.createSymbolicLink(at: symlinkRoot, withDestinationURL: root.appendingPathComponent("Sources"))
    let symlinkedFile = symlinkRoot.appendingPathComponent("Selected/First.swift")
    try expect(config.owner(of: symlinkedFile)?.name == "Core")
    let symlinkOpts = try WorkspaceOptions([symlinkRoot.path], command: "check")
    try expect(try symlinkOpts.selection(in: config) == Set(["Core"]))
    try fails { _ = try WorkspaceOptions(["--emit-only"], command: "regen") }
    try fails { _ = try WorkspaceOptions(["--timeout", "30"], command: "freshness") }

    print("Workspace contract tests passed: selection, defaults, fresh rendering, merge, freshness, atomic planning, concurrent edit guards, proof addition soundness.")
  }
}
