// Collections Stage 1 (LS-09): Swift's value-semantic Set and Dictionary on Dafny's native
// set and map. These pin, with real Dafny under the strict no-warnings policy, the mappings
// the design claims: literals, membership, count, emptiness, keys, lookup-as-Option, and the
// three mutation statements as value reassignment — plus the boundaries that keep the model
// sound: hashable-modeled elements only, decidably distinct literal keys, and the swiftChecked
// count obligations.

import Foundation
import LemmaSwiftCompiler
import LemmaSwiftDafny
import LemmaSwiftSwiftFrontend
import Testing

private func resolve(_ source: String) -> SemanticResolutionResult {
  let raw = SwiftSourceFrontend().parse(
    source: source, sourcePath: "Collections.swift", moduleName: "Core")
  return SemanticResolver(defaultModuleName: "Core")
    .resolve(RawExtractionBundle(files: [raw]))
}

private func emitDafny(
  _ source: String, integerModel: VerificationIntegerModel = .mathematical
) throws -> String {
  let result = resolve(source)
  let typed = try #require(
    result.module, "\(result.diagnostics.map { "\($0.code): \($0.message)" })")
  let lowered = try VerificationLowerer(integerModel: integerModel).lowerOrThrow(typed)
  return try DafnyBackend().emit(lowered)
}

private func verifyWithDafny(_ text: String) throws -> DafnyProcessResult {
  let root = FileManager.default.temporaryDirectory
    .appendingPathComponent("LemmaSwift-collections-\(UUID().uuidString)")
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

// MARK: - Sets

@Test
func setMutationsAndQueriesProveTheirMeanings() throws {
  let dafny = try emitDafny(
    """
    //@ verify
    //@ ensures \\result == 2
    public func sized() -> Int {
      var seen: Set<Int> = [1, 2, 2]
      seen.insert(2)
      seen.remove(1)
      seen.insert(7)
      return seen.count
    }

    //@ verify
    //@ ensures \\result
    public func member() -> Bool {
      var seen: Set<String> = []
      seen.insert("a")
      return seen.contains("a")
    }

    //@ verify
    //@ ensures !\\result
    public func drained() -> Bool {
      var seen: Set<Int> = [3]
      seen.remove(3)
      return seen.isEmpty == false
    }
    """
  )
  #expect(dafny.contains("seen := seen + {2};"))
  #expect(dafny.contains("seen := seen - {1};"))
  let result = try verifyWithDafny(dafny)
  #expect(result.succeeded, "\(result.stdout)")
}

// MARK: - Dictionaries

@Test
func dictionaryLiteralLookupUpdateAndRemovalProve() throws {
  let dafny = try emitDafny(
    """
    //@ verify
    //@ ensures \\result == 2
    public func updated() -> Int {
      var ages: [String: Int] = ["a": 1]
      ages["b"] = 2
      ages["a"] = nil
      ages["b"] = 2
      ages["c"] = 3
      return ages.count
    }

    //@ pure
    //@ verify
    //@ ensures \\result == table[1]
    public func found(_ table: [Int: Int]) -> Int? {
      return table[1]
    }
    """
  )
  #expect(dafny.contains(#"map["a" := 1]"#))
  let result = try verifyWithDafny(dafny)
  #expect(result.succeeded, "\(result.stdout)")
}

@Test
func keysMembershipChainsThroughContains() throws {
  let dafny = try emitDafny(
    """
    //@ pure
    //@ verify
    //@ ensures \\result
    public func known(_ table: [String: Int]) -> Bool {
      let names = table.keys
      return names.contains("a") || !table.keys.contains("a")
    }
    """
  )
  #expect(dafny.contains(".Keys"))
  let result = try verifyWithDafny(dafny)
  #expect(result.succeeded, "\(result.stdout)")
}

// MARK: - Contracts see the same operations

@Test
func contractsSpeakContainsCountAndLookup() throws {
  let dafny = try emitDafny(
    """
    //@ verify
    //@ requires !seen.contains(value)
    //@ ensures \\result == seen.count + 1
    public func grown(_ seen: Set<Int>, _ value: Int) -> Int {
      var next = seen
      next.insert(value)
      return next.count
    }
    """
  )
  let result = try verifyWithDafny(dafny)
  #expect(result.succeeded, "\(result.stdout)")
}

// MARK: - The boundaries

@Test
func unsoundCollectionShapesAreRefused() {
  for (body, code) in [
    // A struct with its own `==` hashes by whatever that means; the synthesized case is a key
    // since Hashable Stage 2, and `Set<[Int]>` with it.
    (
      "struct K: Hashable { let x: Int; static func == (a: K, b: K) -> Bool { a.x == b.x } }\n"
        + "//@ verify\npublic func f(_ s: Set<K>) -> Int { return s.count }",
      "semantic.type.unsupported-hashable"
    ),
    ("func f() -> Int { let d = [1: 2]; return d.count }", "semantic.dictionary.ambiguous"),
    (
      "func f(_ k: Int) -> Int { let d: [Int: Int] = [k: 2]; return d.count }",
      "semantic.dictionary.non-literal-key"
    ),
    (
      "func f() -> Int { let d: [Int: Int] = [1: 2, 1: 3]; return d.count }",
      "semantic.dictionary.duplicate-key"
    ),
    (
      "func f() -> Int { var xs: [Int] = [1]; xs[0] = 2; return xs[0] }",
      "semantic.subscript-assignment.unsupported-base"
    ),
  ] {
    let result = resolve("//@ verify\npublic \(body)\n")
    #expect(!result.succeeded, Comment(rawValue: body))
    #expect(
      result.diagnostics.contains { $0.code == code },
      Comment(rawValue: "\(body) -> \(result.diagnostics.map(\.code))"))
  }
}

@Test
func swiftCheckedBoundsTheCounts() throws {
  let dafny = try emitDafny(
    """
    //@ verify
    //@ requires seen.count < Int.max
    //@ ensures \\result >= 0
    public func counted(_ seen: Set<Int>) -> Int {
      var next = seen
      next.insert(1)
      return next.count
    }
    """,
    integerModel: .swiftChecked
  )
  #expect(dafny.contains("requires (InInt64(|seen|))"))
  #expect(dafny.contains("assert InInt64(|next| + 1);"))
  let result = try verifyWithDafny(dafny)
  #expect(result.succeeded, "\(result.stdout)")
}
