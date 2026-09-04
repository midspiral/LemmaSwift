// The grapheme text profile: unicodeNFC plus segmentation. `.count` is the number of extended
// grapheme clusters, `Character` is one cluster, and `hasPrefix`/`hasSuffix` compare clusters by
// normal form, as Swift compares Characters. Dafny never segments: `Clusters` is an opaque
// function whose axioms are the shape of any segmentation and the clusters of every literal the
// module spells, computed by the toolchain's conformance-tested UAX #29 implementation and named
// in the header as trust. These prove, with real Dafny, the counts Swift's own runtime reports
// on the adversarial fixtures, the affix semantics on the case that separates cluster-wise from
// normal-form prefix, and Character equality; and refute count additivity and unrelated prefixes.

import Foundation
import LemmaSwiftCompiler
import LemmaSwiftDafny
import LemmaSwiftSwiftFrontend
import LemmaSwiftUnicode
import Testing

private func resolve(
  _ source: String, textProfile: VerificationTextProfile = .grapheme
) -> SemanticResolutionResult {
  let raw = SwiftSourceFrontend().parse(
    source: source, sourcePath: "Display.swift", moduleName: "Core")
  return SemanticResolver(defaultModuleName: "Core", textProfile: textProfile)
    .resolve(RawExtractionBundle(files: [raw]))
}

private func emitDafny(
  _ source: String, integerModel: VerificationIntegerModel = .mathematical
) throws -> String {
  let result = resolve(source)
  let typed = try #require(
    result.module, "\(result.diagnostics.map { "\($0.code): \($0.message)" })")
  let lowered = try VerificationLowerer(integerModel: integerModel, textProfile: .grapheme)
    .lowerOrThrow(typed)
  return try DafnyBackend().emit(lowered)
}

private func verifyWithDafny(_ text: String) throws -> Bool {
  let root = FileManager.default.temporaryDirectory
    .appendingPathComponent("LemmaSwift-grapheme-\(UUID().uuidString)")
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

// MARK: - Counts, proved against Swift's runtime

/// Spelled with escapes so this file stays ASCII; the expected counts come from the pinned
/// Swift toolchain when the test runs, and Dafny proves the summary reaches the same numbers.
private let countFixtures: [(spelling: String, value: String)] = [
  (#""cafe\u{301}""#, "cafe\u{301}"),
  (#""\r\n""#, "\r\n"),
  (#""\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}""#, "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}"),
  (#""\u{1F1FA}\u{1F1F8}\u{1F1FA}\u{1F1F8}""#, "\u{1F1FA}\u{1F1F8}\u{1F1FA}\u{1F1F8}"),
  (#""\u{1F1FA}\u{1F1F8}\u{1F1FA}""#, "\u{1F1FA}\u{1F1F8}\u{1F1FA}"),
  (#""\u{0915}\u{094D}\u{0915}""#, "\u{0915}\u{094D}\u{0915}"),
  (#""\u{1112}\u{1161}\u{11AB}""#, "\u{1112}\u{1161}\u{11AB}"),
  (#""\u{0E01}\u{0E33}""#, "\u{0E01}\u{0E33}"),
  (#""a\u{200D}b""#, "a\u{200D}b"),
  (#""\u{2764}\u{FE0F}""#, "\u{2764}\u{FE0F}"),
  (#""x\u{300}\u{301}""#, "x\u{300}\u{301}"),
  (#""""#, ""),
]

@Test
func adversarialCountsAgreeWithSwiftsRuntime() throws {
  var source = ""
  for (index, fixture) in countFixtures.enumerated() {
    source += """
      //@ pure
      //@ verify
      //@ ensures \\result == \(fixture.value.count)
      public func count\(index)() -> Int { return \(fixture.spelling).count }

      """
  }
  let dafny = try emitDafny(source)
  #expect(dafny.contains("// Text profile: grapheme-1+ucd\(UnicodeTables.version)-"))
  #expect(dafny.contains("UAX #15 and UAX #29 conformance-tested"))
  #expect(dafny.contains("function {:axiom} Clusters(s: string): seq<string>"))
  // CR has no named Dafny escape, so the emitter spells it `\U{D}`.
  #expect(dafny.contains(#"ensures s == "\U{D}\n" ==> Clusters(s) == ["\U{D}\n"]"#))
  #expect(try verifyWithDafny(dafny))
}

@Test
func countIsNotAdditiveAcrossConcatenation() throws {
  // The design's forbidden shortcut, refuted rather than assumed: a join may merge clusters.
  let clusters = try emitDafny(
    """
    //@ pure
    //@ verify
    //@ ensures \\result.count == a.count + b.count
    public func joined(_ a: String, _ b: String) -> String { return a + b }
    """
  )
  #expect(try !verifyWithDafny(clusters))
  let scalars = try emitDafny(
    """
    //@ pure
    //@ verify
    //@ ensures \\result.unicodeScalars.count == a.unicodeScalars.count + b.unicodeScalars.count
    public func joined(_ a: String, _ b: String) -> String { return a + b }
    """
  )
  #expect(try verifyWithDafny(scalars))
}

// MARK: - Affix queries compare Characters

@Test
func affixQueriesCompareClustersByNormalForm() throws {
  // `"x\u{300}\u{301}"` is one Character and `"x\u{300}"` another, so Swift says no prefix
  // even though the scalar sequence — and its normal form — starts with the shorter one.
  let dafny = try emitDafny(
    """
    //@ pure
    //@ verify
    //@ ensures \\result
    public func composedPrefix() -> Bool { return "\\u{E9}x".hasPrefix("e\\u{301}") }

    //@ pure
    //@ verify
    //@ ensures !\\result
    public func splitCluster() -> Bool { return "x\\u{300}\\u{301}".hasPrefix("x\\u{300}") }

    //@ pure
    //@ verify
    //@ ensures \\result
    public func reflexive(_ s: String) -> Bool { return s.hasPrefix(s) && s.hasSuffix("") }

    //@ pure
    //@ verify
    //@ ensures \\result
    public func tail() -> Bool { return "\\u{E9}x".hasSuffix("x") }
    """
  )
  #expect(dafny.contains("HasPrefix(s, s)"))
  #expect(try verifyWithDafny(dafny))
}

@Test
func anUnrelatedPrefixIsNotProvable() throws {
  let dafny = try emitDafny(
    """
    //@ pure
    //@ verify
    //@ ensures \\result
    public func claim(_ s: String) -> Bool { return s.hasPrefix("x") }
    """
  )
  #expect(try !verifyWithDafny(dafny))
}

// MARK: - Character

@Test
func aCharacterIsOneClusterComparedByNormalForm() throws {
  let dafny = try emitDafny(
    """
    //@ pure
    //@ verify
    //@ ensures \\result <==> c == "\\u{E9}"
    public func isAccentedE(_ c: Character) -> Bool { return c == "e\\u{301}" }
    """
  )
  #expect(dafny.contains("isAccentedE(c: string): bool"))
  #expect(dafny.contains("requires (|Clusters(c)| == 1)"))
  #expect(try verifyWithDafny(dafny))
}

@Test
func characterLiteralsMustBeOneCluster() {
  let two = resolve("//@ pure\n//@ verify\npublic func f() -> Character { return \"ab\" }")
  #expect(two.diagnostics.contains { $0.code == "semantic.character.literal-not-single-cluster" })
  let family = resolve(
    "//@ pure\n//@ verify\npublic func f() -> Character { return \"\\u{1F468}\\u{200D}\\u{1F469}\" }")
  #expect(family.succeeded, "\(family.diagnostics.map(\.code))")
}

@Test
func characterNeedsTheGraphemeProfile() {
  let result = resolve(
    "//@ pure\n//@ verify\npublic func f(_ c: Character) -> Bool { return true }",
    textProfile: .unicodeNFC)
  #expect(result.diagnostics.contains { $0.code == "semantic.character.outside-profile" })
}

// MARK: - Bounds and what stays refused

@Test
func aCheckedCountIsBoundedThroughTheByteLength() throws {
  let dafny = try emitDafny(
    """
    //@ pure
    //@ verify
    public func length(_ s: String) -> Int { return s.count }
    """,
    integerModel: .swiftChecked
  )
  #expect(dafny.contains("GraphemeCount(s)"))
  #expect(dafny.contains("requires (InInt64(UTF8Length(s)))"))
  #expect(try verifyWithDafny(dafny))
}

@Test
func stringKeysStayRefused() {
  let result = resolve("//@ pure\n//@ verify\npublic func f(_ names: Set<String>) -> Int { return 0 }")
  #expect(result.diagnostics.contains { $0.code == "semantic.type.unsupported-hashable" })
}

@Test
func literalsTheSupportedUnicodeVersionsSegmentDifferentlyAreRefused() {
  // U+2701 lost Extended_Pictographic in Unicode 17: one cluster under 16.0.0, two under 17.0.0.
  // Its cluster axiom could not hold on every runtime in the range, so the grapheme profile
  // refuses to spell it; the scalar profiles never segment and admit it.
  let source = """
    //@ pure
    //@ verify
    public func scissors() -> String { return "\\u{2701}\\u{200D}\\u{2701}" }
    """
  let refused = resolve(source)
  #expect(refused.diagnostics.contains { $0.code == "semantic.text.literal-unstable-across-unicode" })
  #expect(resolve(source, textProfile: .unicodeNFC).diagnostics.isEmpty)
  let character = resolve(
    "//@ pure\n//@ verify\npublic func c() -> Character { return \"\\u{2701}\\u{200D}\\u{2701}\" }")
  #expect(character.diagnostics.contains { $0.code == "semantic.text.literal-unstable-across-unicode" })
}
