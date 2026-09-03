// The unicodeNFC text profile: the scalar model of utf8Bytes plus Swift's `==`, which is
// canonical equivalence — equality of NFC normal forms. Dafny never computes a normal form:
// `NFC` is an opaque function whose axioms are the properties of canonical equivalence and the
// normal form of every literal the module spells, computed by the toolchain's conformance-tested
// implementation and named in the header as trust. These prove, with real Dafny, that a
// decomposed literal equals its composed form, that equality is a congruence for concatenation,
// that emptiness survives normalization, and that distinct strings are not made equal; and they
// pin what a scalar-plus-normalization model still cannot decide.

import Foundation
import LemmaSwiftCompiler
import LemmaSwiftDafny
import LemmaSwiftSwiftFrontend
import LemmaSwiftUnicode
import Testing

private func resolve(_ source: String) -> SemanticResolutionResult {
  let raw = SwiftSourceFrontend().parse(
    source: source, sourcePath: "Names.swift", moduleName: "Core")
  return SemanticResolver(defaultModuleName: "Core", textProfile: .unicodeNFC)
    .resolve(RawExtractionBundle(files: [raw]))
}

private func emitDafny(
  _ source: String, integerModel: VerificationIntegerModel = .mathematical
) throws -> String {
  let result = resolve(source)
  let typed = try #require(
    result.module, "\(result.diagnostics.map { "\($0.code): \($0.message)" })")
  let lowered = try VerificationLowerer(integerModel: integerModel, textProfile: .unicodeNFC)
    .lowerOrThrow(typed)
  return try DafnyBackend().emit(lowered)
}

private func verifyWithDafny(_ text: String) throws -> Bool {
  let root = FileManager.default.temporaryDirectory
    .appendingPathComponent("LemmaSwift-nfc-\(UUID().uuidString)")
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
  return try DafnyRunner().verify(configurationURL: configURL).succeeded
}

// MARK: - Equality is canonical equivalence

@Test
func aDecomposedLiteralEqualsItsComposedForm() throws {
  let dafny = try emitDafny(
    """
    //@ pure
    //@ verify
    //@ ensures \\result == "caf\\u{E9}"
    public func cafe() -> String { return "cafe\\u{301}" }
    """
  )
  #expect(dafny.contains("// Text profile: unicode-nfc-1+ucd\(UnicodeTables.version)-"))
  #expect(dafny.contains("TRUSTED normalization summary"))
  #expect(dafny.contains("function {:axiom} NFC(s: string): string"))
  #expect(dafny.contains(#"ensures s == "cafe\U{301}" ==> NFC(s) == "caf\U{E9}""#))
  #expect(dafny.contains(#"(NFC(cafe()) == NFC("caf\U{E9}"))"#))
  #expect(try verifyWithDafny(dafny))
}

@Test
func inequalityIsTheNegation() throws {
  let dafny = try emitDafny(
    """
    //@ pure
    //@ verify
    //@ ensures \\result <==> !(a == b)
    public func differs(_ a: String, _ b: String) -> Bool { return a != b }
    """
  )
  #expect(dafny.contains("(NFC(a) != NFC(b))"))
  #expect(try verifyWithDafny(dafny))
}

@Test
func equalityIsACongruenceForConcatenation() throws {
  // `a == b` must give `a + c == b + c` where equality is by normal form: the concatenation
  // wrapper carries that fact, because raw sequence `+` says nothing about `NFC`.
  let dafny = try emitDafny(
    """
    //@ pure
    //@ verify
    //@ requires a == b
    //@ ensures \\result == b + c
    //@ ensures \\result.utf8.count == a.utf8.count + c.utf8.count
    public func joined(_ a: String, _ b: String, _ c: String) -> String { return a + c }
    """
  )
  #expect(dafny.contains("ensures NFC(ConcatString(left, right)) == NFC(NFC(left) + NFC(right))"))
  #expect(try verifyWithDafny(dafny))
}

@Test
func emptinessSurvivesNormalization() throws {
  let dafny = try emitDafny(
    """
    //@ pure
    //@ verify
    //@ ensures \\result <==> s == ""
    public func blank(_ s: String) -> Bool { return s.isEmpty }
    """
  )
  #expect(try verifyWithDafny(dafny))
}

@Test
func byteCountsStayOnTheRawScalars() throws {
  // Equal strings may have different byte counts; the counts are about the value, not its
  // normal form, exactly as Swift reports them.
  let dafny = try emitDafny(
    """
    //@ pure
    //@ verify
    //@ ensures \\result == 5
    public func composed() -> Int { return "caf\\u{E9}".utf8.count }

    //@ pure
    //@ verify
    //@ ensures \\result == 6
    public func decomposed() -> Int { return "cafe\\u{301}".utf8.count }

    //@ pure
    //@ verify
    //@ ensures \\result
    public func same() -> Bool { return "caf\\u{E9}" == "cafe\\u{301}" }
    """
  )
  #expect(try verifyWithDafny(dafny))
}

// MARK: - The axioms give nothing away

@Test
func distinctStringsAreNotMadeEqual() throws {
  for body in [#"return "x" == "y""#, #"return "cafe" == "caf\u{E9}""#] {
    let dafny = try emitDafny(
      """
      //@ pure
      //@ verify
      //@ ensures \\result
      public func claim() -> Bool { \(body) }
      """
    )
    #expect(try !verifyWithDafny(dafny), Comment(rawValue: body))
  }
}

@Test
func aLiteralIsNotEqualToAnUnrelatedParameter() throws {
  let dafny = try emitDafny(
    """
    //@ pure
    //@ verify
    //@ ensures \\result
    public func claim(_ s: String) -> Bool { return s == "abc" }
    """
  )
  #expect(try !verifyWithDafny(dafny))
}

// MARK: - What normalization does not decide

@Test
func segmentationDependentOperationsAreRefused() {
  let cases: [(body: String, code: String)] = [
    ("public func f(_ s: String) -> Int { return s.count }",
     "semantic.member.text-count-outside-profile"),
    ("public func f(_ s: String, _ t: String) -> Bool { return s.hasPrefix(t) }",
     "semantic.call.text-operation-outside-profile"),
    ("public func f(_ names: Set<String>) -> Int { return 0 }",
     "semantic.type.unsupported-hashable"),
    ("public func f(_ names: [String], _ name: String) -> Bool { return names == [name] }",
     "semantic.equality.unfaithful"),
  ]
  for testCase in cases {
    let result = resolve("//@ pure\n//@ verify\n" + testCase.body)
    #expect(!result.succeeded, Comment(rawValue: testCase.body))
    #expect(
      result.diagnostics.contains { $0.code == testCase.code },
      Comment(rawValue: "\(testCase.body): \(result.diagnostics.map(\.code))"))
  }
}
