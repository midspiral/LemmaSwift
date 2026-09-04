// The higher text APIs, each defined on a model an earlier rung established rather than trusted
// anew: interpolation renders integers and Booleans through Dafny functions proved to produce
// ASCII decimal text and `true`/`false`; String-backed raw enums compare raw values by the
// profile's equality; and, under the grapheme profile, `first`/`last`, `Array(s)`, `String(c)`,
// `prefix`/`dropFirst`/`dropLast`, `contains(Character)`, and `for c in s` are all spelled on the
// segmentation summary with two stability axioms. These prove the claims with real Dafny across
// profiles, and pin the refusals where a profile cannot define an operation.

import Foundation
import LemmaSwiftCompiler
import LemmaSwiftDafny
import LemmaSwiftSwiftFrontend
import Testing

private func resolve(
  _ source: String, textProfile: VerificationTextProfile
) -> SemanticResolutionResult {
  let raw = SwiftSourceFrontend().parse(
    source: source, sourcePath: "Text.swift", moduleName: "Core")
  return SemanticResolver(defaultModuleName: "Core", textProfile: textProfile)
    .resolve(RawExtractionBundle(files: [raw]))
}

private func emitDafny(
  _ source: String, textProfile: VerificationTextProfile,
  integerModel: VerificationIntegerModel = .mathematical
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
    .appendingPathComponent("LemmaSwift-textapi-\(UUID().uuidString)")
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

// MARK: - Interpolation

@Test
func interpolationRendersIntegersBooleansStringsAndCharacters() throws {
  // The same claim under the sequence-equality profile and the normalizing one: the decimal
  // rendering is ASCII, so it is its own normal form.
  for profile in [VerificationTextProfile.asciiNoCR, .grapheme] {
    let dafny = try emitDafny(
      """
      //@ pure
      //@ verify
      //@ requires n == 42
      //@ ensures \\result == "42 items"
      public func items(_ n: Int) -> String { return "\\(n) items" }

      //@ pure
      //@ verify
      //@ ensures \\result == "yes:true"
      public func flag() -> String { return "yes:\\(1 < 2)" }

      //@ pure
      //@ verify
      //@ ensures \\result == name + "!"
      public func shout(_ name: String) -> String { return "\\(name)!" }
      """,
      textProfile: profile
    )
    #expect(dafny.contains("IntToString(n)"), Comment(rawValue: profile.rawValue))
    #expect(dafny.contains("BoolToString("), Comment(rawValue: profile.rawValue))
    #expect(try verifyWithDafny(dafny), Comment(rawValue: profile.rawValue))
  }
}

@Test
func interpolatedIntegersAreDecimalAsSwiftSpellsThem() throws {
  // Differential against the pinned Swift: the expected text is Swift's own rendering.
  let fixtures: [Int64] = [0, 7, -7, 42, 1000, -999, 65535, 123456789]
  var source = ""
  for (index, value) in fixtures.enumerated() {
    source += """
      //@ pure
      //@ verify
      //@ ensures \\result == "\("\(value)")"
      public func render\(index)() -> String { return "\\(\(value < 0 ? "(\(value))" : "\(value)"))" }

      """
  }
  #expect(try verifyWithDafny(try emitDafny(source, textProfile: .asciiNoCR)))
}

@Test
func interpolationOfAnUndefinedRenderingIsRefused() {
  let result = resolve(
    "//@ pure\n//@ verify\npublic func f(_ xs: [Int]) -> String { return \"\\(xs)\" }",
    textProfile: .asciiNoCR)
  #expect(result.diagnostics.contains { $0.code == "semantic.interpolation.unsupported-type" })
}

// MARK: - String-backed raw enums

@Test
func stringRawEnumsCompareByTheProfilesEquality() throws {
  let source = """
    public enum Suit: String, Equatable, Sendable {
      case hearts
      case spades = "S"
    }

    //@ pure
    //@ verify
    //@ ensures \\result == "hearts"
    public func heartsRawValue() -> String { return Suit.hearts.rawValue }

    //@ pure
    //@ verify
    //@ ensures \\result == Suit(suit.rawValue)
    public func rebuilt(_ suit: Suit) -> Suit? { return Suit(rawValue: suit.rawValue) }

    //@ pure
    //@ verify
    //@ ensures \\result == nil
    public func unknown() -> Suit? { return Suit(rawValue: "clubs") }
    """
  let ascii = try emitDafny(source, textProfile: .asciiNoCR)
  #expect(ascii.contains(#"case Suit_hearts => "hearts""#))
  #expect(ascii.contains(#"(if (candidate == "S") then Some(Suit_spades)"#) || ascii.contains(#"== "S")"#))
  #expect(try verifyWithDafny(ascii))
  let nfc = try emitDafny(
    """
    public enum Accent: String, Equatable, Sendable {
      case composed = "caf\\u{E9}"
    }

    //@ pure
    //@ verify
    //@ ensures \\result == Accent.composed
    public func decomposedSpelling() -> Accent? { return Accent(rawValue: "cafe\\u{301}") }
    """,
    textProfile: .unicodeNFC
  )
  #expect(nfc.contains(#"(NFC(candidate) == NFC("caf\U{E9}"))"#) || nfc.contains("NFC("))
  #expect(try verifyWithDafny(nfc))
}

@Test
func stringRawEnumsNeedAProfileThatModelsEquality() {
  // Each enum is reached from a verified function: unreachable declarations are not judged.
  let source = """
    public enum Suit: String, Equatable, Sendable { case hearts }
    //@ pure
    //@ verify
    public func f(_ suit: Suit) -> String { return suit.rawValue }
    """
  let refused = resolve(source, textProfile: .utf8Bytes)
  #expect(refused.diagnostics.contains { $0.code == "semantic.enum.raw-type" })
  let outsideDomain = resolve(
    """
    public enum Accent: String, Equatable, Sendable { case composed = "caf\\u{E9}" }
    //@ pure
    //@ verify
    public func f(_ accent: Accent) -> String { return accent.rawValue }
    """,
    textProfile: .asciiNoCR)
  #expect(outsideDomain.diagnostics.contains { $0.code == "semantic.string.literal-outside-model" })
}

@Test
func stringRawEnumsRefuseValuesTheUnicodeVersionsSegmentDifferently() {
  // A raw value is a literal the grapheme profile must spell, so the cross-version rule applies
  // to it too: U+2701 ZWJ U+2701 is one cluster under 16.0.0 and two under 17.0.0.
  let unstable = resolve(
    """
    public enum Cut: String, Equatable, Sendable { case scissors = "\\u{2701}\\u{200D}\\u{2701}" }
    //@ pure
    //@ verify
    public func f(_ cut: Cut) -> String { return cut.rawValue }
    """,
    textProfile: .grapheme)
  #expect(unstable.diagnostics.contains { $0.code == "semantic.text.literal-unstable-across-unicode" })
}

// MARK: - Cluster APIs under grapheme

@Test
func slicingIsByWholeCharactersAndClamps() throws {
  let dafny = try emitDafny(
    """
    //@ pure
    //@ verify
    //@ requires 0 <= n && n <= s.count
    //@ ensures \\result.count == n
    public func head(_ s: String, _ n: Int) -> String { return String(s.prefix(n)) }

    //@ pure
    //@ verify
    //@ requires 0 <= n && n <= s.count
    //@ ensures \\result.count == s.count - n
    public func tail(_ s: String, _ n: Int) -> String { return String(s.dropFirst(n)) }

    //@ pure
    //@ verify
    //@ ensures \\result.count == 0
    public func nothingLeft(_ s: String) -> String { return String(s.dropLast(s.count)) }

    //@ pure
    //@ verify
    //@ ensures \\result == s.count
    public func characters(_ s: String) -> Int { return Array(s).count }
    """,
    textProfile: .grapheme
  )
  #expect(dafny.contains("PrefixClusters(s, n)"))
  #expect(dafny.contains("requires 0 <= n"))
  #expect(try verifyWithDafny(dafny))
}

@Test
func aNegativeSliceIsATrapAndAnObligation() throws {
  let dafny = try emitDafny(
    """
    //@ pure
    //@ verify
    public func head(_ s: String, _ n: Int) -> String { return String(s.prefix(n)) }
    """,
    textProfile: .grapheme
  )
  #expect(try !verifyWithDafny(dafny))
}

@Test
func firstLastAndContainsAreCharacterWise() throws {
  let dafny = try emitDafny(
    """
    //@ pure
    //@ verify
    //@ ensures (\\result != nil) <==> !s.isEmpty
    public func initial(_ s: String) -> Character? { return s.first }

    //@ pure
    //@ verify
    //@ ensures (\\result != nil) <==> !s.isEmpty
    public func final(_ s: String) -> Character? { return s.last }

    //@ pure
    //@ verify
    //@ ensures \\result
    public func hasAccent() -> Bool { return "caf\\u{E9}".contains("e\\u{301}") }

    //@ pure
    //@ verify
    //@ ensures !\\result
    public func noX() -> Bool { return "cafe".contains("x") }

    //@ pure
    //@ verify
    //@ ensures \\result.count == 1
    public func roundTrip(_ c: Character) -> String { return String(c) }
    """,
    textProfile: .grapheme
  )
  #expect(dafny.contains("FirstCluster(s)"))
  #expect(dafny.contains("ContainsCluster("))
  #expect(try verifyWithDafny(dafny))
}

@Test
func aLoopWalksCharacters() throws {
  let dafny = try emitDafny(
    """
    //@ verify
    //@ ensures \\result >= 0
    public func tally(_ s: String) -> Int {
      var n = 0
      //@ invariant n >= 0
      for c in s {
        let single: Character = c
        n = n + 1
      }
      return n
    }
    """,
    textProfile: .grapheme
  )
  #expect(dafny.contains("Clusters(s)"))
  #expect(try verifyWithDafny(dafny))
}

@Test
func clusterAPIsNeedTheGraphemeProfile() {
  for body in [
    "public func f(_ s: String) -> Character? { return s.first }",
    "public func f(_ s: String) -> String { return String(s.prefix(1)) }",
    "public func f(_ s: String) -> Int { return Array(s).count }",
  ] {
    let result = resolve("//@ pure\n//@ verify\n" + body, textProfile: .unicodeNFC)
    #expect(!result.succeeded, Comment(rawValue: body))
  }
}

@Test
func interpolationOfOnlyBooleansStillDefinesIsASCII() throws {
  // `BoolToString` promises `IsASCII`. A module with no integer interpolation and no
  // normalization must still define the predicate, or the emitted Dafny does not resolve.
  for profile in [VerificationTextProfile.asciiNoCR, .utf8Bytes] {
    let dafny = try emitDafny(
      """
      //@ pure
      //@ verify
      public func flag() -> String { return "yes:\\(1 < 2)" }
      """, textProfile: profile)
    #expect(dafny.contains("predicate IsASCII"), Comment(rawValue: profile.rawValue))
    #expect(try verifyWithDafny(dafny), Comment(rawValue: profile.rawValue))
  }
}
