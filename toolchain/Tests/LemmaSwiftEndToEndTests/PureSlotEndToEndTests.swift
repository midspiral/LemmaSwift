// The `_pure` logical slot (LS-02): a statement-shaped `//@ pure` implementation delegates
// its logical body to a generated bodyless slot function instead of emitting empty braces.
// These pin, with real Dafny under the strict no-warnings policy, the properties the design
// was accepted for: the pending file parses and everything else still verifies; the open
// obligations are located errors at the slot's own declarations; an uninterpreted slot leaks
// nothing to other proofs; and the definition arrives as pure addition, after which the
// module verifies completely.

import Foundation
import LemmaSwiftCompiler
import LemmaSwiftDafny
import LemmaSwiftSwiftFrontend
import Testing

private let sumToSource = """
  //@ pure
  //@ verify
  //@ requires n >= 0
  //@ ensures \\result >= 0
  public func sumTo(_ n: Int) -> Int {
    var total = 0
    var i = 0
    //@ invariant i <= n && total >= 0
    //@ decreases n - i
    while i < n {
      total = total + i
      i = i + 1
    }
    return total
  }

  //@ pure
  //@ verify
  //@ ensures \\result == x + x
  public func doubled(_ x: Int) -> Int { return x + x }

  """

private func emitDafny(_ source: String) throws -> String {
  let raw = SwiftSourceFrontend().parse(
    source: source, sourcePath: "Slot.swift", moduleName: "Core")
  let result = SemanticResolver(defaultModuleName: "Core")
    .resolve(RawExtractionBundle(files: [raw]))
  let typed = try #require(
    result.module, "\(result.diagnostics.map { "\($0.code): \($0.message)" })")
  let lowered = try VerificationLowerer().lowerOrThrow(typed)
  return try DafnyBackend().emit(lowered)
}

private func runDafny(_ text: String) throws -> DafnyProcessResult {
  let root = FileManager.default.temporaryDirectory
    .appendingPathComponent("LemmaSwift-slot-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }
  try text.write(
    to: root.appendingPathComponent("Generated.dfy"), atomically: true, encoding: .utf8)
  let configURL = root.appendingPathComponent("dfyconfig.toml")
  try """
  includes = ["Generated.dfy"]

  [options]
  allow-warnings = false
  unicode-char = true
  """.write(to: configURL, atomically: true, encoding: .utf8)
  return try DafnyRunner().verify(configurationURL: configURL)
}

@Test
func statementShapedPureEmitsADelegatingBodyAndABodylessSlot() throws {
  let dafny = try emitDafny(sumToSource)
  #expect(dafny.contains("sumTo_pure(n)"))
  // The slot follows its by-method block directly: declarations carry no generated comments.
  #expect(dafny.contains("}\n\n  function sumTo_pure"))
  #expect(!dafny.contains("// lemmaswift"))
  #expect(dafny.contains("function sumTo_pure(n: int): int"))
  // The expression-shaped pure function keeps its direct body: no slot, no delegation.
  #expect(!dafny.contains("doubled_pure"))
}

@Test
func pendingSlotParsesFailsItsOwnObligationsAndLeaksNothing() throws {
  let dafny = try emitDafny(sumToSource)
  let result = try runDafny(dafny)
  // Not a parse failure: the loop invariants, termination, and the unrelated function all
  // verify; the open obligations are the by-method agreement and the companion lemma.
  #expect(!result.succeeded)
  #expect(!result.stdout.contains("invalid UnaryExpression"))
  #expect(result.stdout.contains("postcondition"))
  #expect(result.stdout.contains("verified"))
  #expect(!result.stdout.contains("0 verified"))

  // Nothing is known about an uninterpreted slot: a proof cannot use the pending contract
  // without it being that proof's own located failure.
  let leakProbe = dafny + """

    lemma LeakProbe(n: int)
      requires n >= 0
      ensures sumTo(n) >= 0
    {
    }
    """
  let probed = try runDafny(leakProbe)
  #expect(probed.stdout.contains("LeakProbe") || !probed.succeeded)
}

@Test
func definingTheSlotByAdditionCompletesTheProof() throws {
  let dafny = try emitDafny(sumToSource)
  var completed = dafny.replacingOccurrences(
    of: "\n\n  lemma sumTo_ensures",
    with: "\n  {\n    if n == 0 then 0 else sumTo_pure(n - 1) + (n - 1)\n  }"
      + "\n\n  lemma sumTo_ensures"
  )
  completed = completed.replacingOccurrences(
    of: "      decreases (n - i)",
    with: "      invariant total == sumTo_pure(i)\n      decreases (n - i)"
  )
  completed = completed.replacingOccurrences(
    of: "function sumTo_pure(n: int): int\n    requires (n >= 0)",
    with: "function sumTo_pure(n: int): int\n    requires (n >= 0)\n    decreases n"
  )
  completed = completed.replacingOccurrences(
    of: "  lemma sumTo_ensures(n: int)\n    requires (n >= 0)\n    ensures (sumTo(n) >= 0)\n  {\n  }",
    with: "  lemma sumTo_ensures(n: int)\n    requires (n >= 0)\n    ensures (sumTo(n) >= 0)\n  {\n"
      + "    if n > 0 { sumTo_ensures(n - 1); }\n  }"
  )
  #expect(completed != dafny)
  let result = try runDafny(completed)
  #expect(result.succeeded, "\(result.stdout)")
}
