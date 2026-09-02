// The utf8Bytes text profile: every Swift String is admitted, modelled as its Unicode scalar
// sequence — Dafny's own `string` under the pinned `unicode-char = true`, so no domain
// obligation exists and nothing about the domain is trusted. What the model decides is scalar
// and UTF-8 byte counts; what it refuses is everything a scalar sequence does not determine:
// Swift's canonical-equivalence `==`, grapheme `.count`, and the affix queries. These pin the
// admissions and refusals, prove the byte-count model against Swift's own runtime on the
// adversarial fixtures the design names, and — with real Dafny — the additivity and bound
// claims concatenation makes under both integer models.

import Foundation
import LemmaSwiftCompiler
import LemmaSwiftDafny
import LemmaSwiftSwiftFrontend
import Testing

private func resolve(
  _ source: String, textProfile: VerificationTextProfile = .utf8Bytes
) -> SemanticResolutionResult {
  let raw = SwiftSourceFrontend().parse(
    source: source, sourcePath: "Text.swift", moduleName: "Core")
  return SemanticResolver(defaultModuleName: "Core", textProfile: textProfile)
    .resolve(RawExtractionBundle(files: [raw]))
}

private func emitDafny(
  _ source: String,
  integerModel: VerificationIntegerModel = .mathematical,
  textProfile: VerificationTextProfile = .utf8Bytes
) throws -> String {
  let result = resolve(source, textProfile: textProfile)
  let typed = try #require(
    result.module, "\(result.diagnostics.map { "\($0.code): \($0.message)" })")
  let lowered = try VerificationLowerer(integerModel: integerModel, textProfile: textProfile)
    .lowerOrThrow(typed)
  return try DafnyBackend().emit(lowered)
}

private func verifyWithDafny(_ text: String) throws -> Bool {
  let root = FileManager.default.temporaryDirectory
    .appendingPathComponent("LemmaSwift-utf8-\(UUID().uuidString)")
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

// MARK: - The domain

@Test
func everyStringIsAdmittedWithoutADomainObligation() throws {
  let dafny = try emitDafny(
    """
    //@ pure
    //@ verify
    //@ ensures \\result == title.unicodeScalars.count
    public func scalars(_ title: String) -> Int { return title.unicodeScalars.count }
    """
  )
  #expect(dafny.contains("// Text profile: utf8-bytes-1;"))
  #expect(dafny.contains("no caller premise"))
  #expect(!dafny.contains("as int < 128"))
  #expect(dafny.contains("|title|"))
  #expect(try verifyWithDafny(dafny))
}

@Test
func literalsSpellOneEscapePerScalarNotPerByte() throws {
  let dafny = try emitDafny(
    """
    //@ pure
    //@ verify
    public func greeting() -> String { return "caf\\u{E9} \\u{1F600}" }
    """
  )
  #expect(dafny.contains(#""caf\U{E9} \U{1F600}""#))
  #expect(!dafny.contains(#"\U{C3}"#))
}

// MARK: - Byte counts, proved against Swift's runtime

/// Each fixture is spelled with escapes so this file stays ASCII. The expected counts come from
/// the pinned Swift toolchain when the test runs, and Dafny proves the model reaches the same
/// numbers: a differential test whose oracle is Swift itself and whose subject is the proof.
private let adversarialFixtures: [(spelling: String, value: String)] = [
  (#""caf\u{E9}""#, "caf\u{E9}"),
  (#""cafe\u{301}""#, "cafe\u{301}"),
  (#""\u{D55C}\u{AE00}""#, "\u{D55C}\u{AE00}"),
  (#""\u{301}""#, "\u{301}"),
  (#""\r\n""#, "\r\n"),
  (#""\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}""#, "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}"),
  (#""\u{1F1FA}\u{1F1F8}""#, "\u{1F1FA}\u{1F1F8}"),
  (#""\u{2764}\u{FE0F}""#, "\u{2764}\u{FE0F}"),
  (#""\u{1F600}""#, "\u{1F600}"),
  (#""\u{7FF}\u{800}\u{FFFF}\u{10000}""#, "\u{7FF}\u{800}\u{FFFF}\u{10000}"),
]

@Test
func adversarialLiteralsAgreeWithSwiftsRuntime() throws {
  var source = ""
  for (index, fixture) in adversarialFixtures.enumerated() {
    source += """
      //@ pure
      //@ verify
      //@ ensures \\result == \(fixture.value.utf8.count)
      public func bytes\(index)() -> Int { return \(fixture.spelling).utf8.count }

      //@ pure
      //@ verify
      //@ ensures \\result == \(fixture.value.unicodeScalars.count)
      public func scalars\(index)() -> Int { return \(fixture.spelling).unicodeScalars.count }

      """
  }
  let dafny = try emitDafny(source)
  #expect(dafny.contains("function UTF8Length(s: string): int"))
  #expect(try verifyWithDafny(dafny))
}

@Test
func aWrongByteCountIsRefutedByDafny() throws {
  // The differential test above would be vacuous if Dafny accepted any number.
  let dafny = try emitDafny(
    """
    //@ pure
    //@ verify
    //@ ensures \\result == 1
    public func bytes() -> Int { return "\\u{E9}".utf8.count }
    """
  )
  #expect(try !verifyWithDafny(dafny))
}

// MARK: - Concatenation

@Test
func byteCountIsAdditiveAcrossConcatenation() throws {
  let dafny = try emitDafny(
    """
    //@ pure
    //@ verify
    //@ ensures \\result.utf8.count == left.utf8.count + right.utf8.count
    //@ ensures \\result.unicodeScalars.count == left.unicodeScalars.count + right.unicodeScalars.count
    public func joined(_ left: String, _ right: String) -> String { return left + right }
    """
  )
  // Sequence `+` alone would not let Dafny unfold the recursive byte length across the join;
  // the wrapper hands it the additivity lemma, and carries no precondition in this model.
  #expect(dafny.contains("ConcatString(left, right)"))
  #expect(dafny.contains("lemma UTF8LengthAdditive"))
  #expect(!dafny.contains("requires InInt64"))
  #expect(try verifyWithDafny(dafny))
}

@Test
func checkedConcatenationBoundsTheCombinedByteCount() throws {
  let dafny = try emitDafny(
    """
    //@ pure
    //@ verify
    //@ requires left.utf8.count + right.utf8.count <= Int.max
    //@ ensures \\result.utf8.count == left.utf8.count + right.utf8.count
    public func joined(_ left: String, _ right: String) -> String { return left + right }
    """,
    integerModel: .swiftChecked
  )
  // The parameter bound is on bytes — at least the scalar count, so it bounds `|s|` too — and
  // the concatenation's precondition is Swift's own trap condition on the combined count.
  #expect(dafny.contains("requires (InInt64(UTF8Length(left)))"))
  #expect(dafny.contains("requires InInt64(UTF8Length(left) + UTF8Length(right))"))
  #expect(try verifyWithDafny(dafny))
}

// MARK: - What a scalar sequence does not decide

@Test
func equalityGraphemeCountAndAffixQueriesAreRefused() {
  let cases: [(body: String, code: String)] = [
    ("public func f(_ s: String, _ t: String) -> Bool { return s == t }",
     "semantic.equality.unfaithful"),
    ("public func f(_ s: String) -> Int { return s.count }",
     "semantic.member.text-count-outside-profile"),
    ("public func f(_ s: String, _ t: String) -> Bool { return s.hasPrefix(t) }",
     "semantic.call.text-operation-outside-profile"),
    ("public func f(_ s: String, _ t: String) -> Bool { return s.hasSuffix(t) }",
     "semantic.call.text-operation-outside-profile"),
  ]
  for testCase in cases {
    let result = resolve("//@ pure\n//@ verify\n" + testCase.body)
    #expect(!result.succeeded, Comment(rawValue: testCase.body))
    #expect(
      result.diagnostics.contains { $0.code == testCase.code },
      Comment(rawValue: "\(testCase.body): \(result.diagnostics.map(\.code))"))
  }
}

@Test
func membershipInAStringSequenceIsRefusedWithEquality() {
  // `contains` is element equality, so it inherits the profile's verdict on `==`.
  let result = resolve(
    """
    //@ pure
    //@ verify
    public func f(_ names: [String], _ name: String) -> Bool { return names.contains(name) }
    """
  )
  #expect(!result.succeeded)
}

// MARK: - The profile is a selection, not a global

@Test
func theASCIIProfileStillRefusesWhatItAlwaysDid() {
  let result = resolve(
    """
    //@ pure
    //@ verify
    public func f() -> String { return "caf\\u{E9}" }
    """,
    textProfile: .asciiNoCR
  )
  #expect(result.diagnostics.contains { $0.code == "semantic.string.literal-outside-model" })
}

@Test
func viewCountsUnderASCIIAreTheLength() throws {
  // On ASCII every scalar is one byte and one cluster, so both views are `|s|` and agree
  // with `.count` — provable, not assumed.
  let dafny = try emitDafny(
    """
    //@ pure
    //@ verify
    //@ ensures \\result == s.count
    //@ ensures \\result == s.unicodeScalars.count
    public func bytes(_ s: String) -> Int { return s.utf8.count }
    """,
    textProfile: .asciiNoCR
  )
  #expect(dafny.contains("|s|"))
  #expect(!dafny.contains("UTF8Length"))
  #expect(try verifyWithDafny(dafny))
}

@Test
func aFieldNamedUTF8IsAFieldReadNotAView() throws {
  let dafny = try emitDafny(
    """
    public struct Packet {
      public let utf8: [Int]
    }

    //@ pure
    //@ verify
    //@ ensures \\result == packet.utf8.count
    public func size(_ packet: Packet) -> Int { return packet.utf8.count }
    """
  )
  #expect(dafny.contains("|packet.utf8|"))
  #expect(!dafny.contains("UTF8Length"))
  #expect(try verifyWithDafny(dafny))
}

@Test
func stringKeyedCollectionsAreRefused() {
  // Swift hashes and looks up strings by canonical equivalence; Dafny's `set<string>` and
  // `map<string, V>` use scalar equality. Two canonically equivalent keys are one key to Swift
  // and two to Dafny, so neither collection is admitted under this profile.
  for signature in ["_ names: Set<String>) -> Int", "_ ages: [String: Int]) -> Int"] {
    let result = resolve("//@ pure\n//@ verify\npublic func f(\(signature) { return 0 }")
    #expect(!result.succeeded, Comment(rawValue: signature))
    #expect(
      result.diagnostics.contains { $0.code == "semantic.type.unsupported-hashable" },
      Comment(rawValue: "\(signature): \(result.diagnostics.map(\.code))"))
  }
  let ascii = resolve(
    "//@ pure\n//@ verify\npublic func f(_ names: Set<String>) -> Int { return 0 }",
    textProfile: .asciiNoCR)
  #expect(ascii.succeeded)
}
