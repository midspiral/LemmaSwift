// Stage 2 of the text profile: ASCII ergonomics. Literals decode through swift-syntax's own
// `representedLiteralValue` — escapes, raw delimiters, multiline — and land only inside the
// asciiNoCR domain; `isEmpty`, concatenation, and `hasPrefix`/`hasSuffix` are admitted because
// each is exact on that domain. These pin the decoding against values Swift's compiler produces,
// the cross-surface agreement between contract and body spellings of the same escape, the
// refusals at the domain boundary, and — with real Dafny — the proofs the operations claim,
// including checked concatenation's combined-length obligation.

import Foundation
import LemmaSwiftCompiler
import LemmaSwiftDafny
import LemmaSwiftSwiftFrontend
import Testing

private func resolve(_ source: String) -> SemanticResolutionResult {
  let raw = SwiftSourceFrontend().parse(
    source: source, sourcePath: "Text.swift", moduleName: "Core")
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

private func verifyWithDafny(_ text: String) throws -> Bool {
  let root = FileManager.default.temporaryDirectory
    .appendingPathComponent("LemmaSwift-text-\(UUID().uuidString)")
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

// MARK: - Decoded literals

@Test
func escapedLiteralDecodesToTheValueSwiftWouldSee() throws {
  // "a\nb" is three characters; the count is provable only if the escape decoded.
  let dafny = try emitDafny(
    """
    //@ pure
    //@ verify
    //@ ensures \\result.count == 3
    public func ruled() -> String { return "a\\nb" }
    """
  )
  #expect(dafny.contains(#""a\nb""#))
  #expect(try verifyWithDafny(dafny))
}

@Test
func rawAndMultilineLiteralsDecode() throws {
  // The raw literal keeps its backslash-n as two characters; the multiline literal strips
  // indentation and joins its two lines around one newline: 3 + 1 + 3 characters.
  let result = resolve(
    """
    //@ pure
    //@ verify
    //@ ensures \\result.count == 4
    public func raw() -> String { return #"a\\nb"# }

    //@ pure
    //@ verify
    //@ ensures \\result.count == 7
    public func multi() -> String {
      return \"\"\"
        one
        two
        \"\"\"
    }
    """
  )
  #expect(result.succeeded, "\(result.diagnostics.map(\.code))")
}

@Test
func literalsOutsideTheDomainAreRefused() {
  for body in [#"return "caf\u{E9}""#, #"return "a\rb""#] {
    let result = resolve(
      """
      //@ pure
      //@ verify
      public func f() -> String { \(body) }
      """
    )
    #expect(!result.succeeded, Comment(rawValue: body))
    #expect(
      result.diagnostics.contains { $0.code == "semantic.string.literal-outside-model" },
      Comment(rawValue: body))
  }
}

@Test
func interpolationFoldsIntoConcatenation() {
  // Admitted with the higher text APIs: the integer renders through a defined function and
  // the pieces concatenate under the profile's own rule.
  let result = resolve(
    """
    //@ pure
    //@ verify
    public func f(_ x: Int) -> String { return "value \\(x)" }
    """
  )
  #expect(result.succeeded, "\(result.diagnostics.map(\.code))")
}

@Test
func contractAndBodySpellTheSameEscapeAndAgree() throws {
  // The one divergence that must never exist: the specification lexer decodes its escapes and
  // the body decodes Swift's, and "a\nb" must be the same three characters on both surfaces.
  let dafny = try emitDafny(
    """
    //@ pure
    //@ verify
    //@ ensures \\result == "a\\nb"
    public func ruled() -> String { return "a\\nb" }
    """
  )
  #expect(try verifyWithDafny(dafny))
}

// MARK: - Operations

@Test
func concatenationProvesCountAdditivity() throws {
  // Exact on this domain precisely because CR is excluded: no join can merge clusters.
  let dafny = try emitDafny(
    """
    //@ pure
    //@ verify
    //@ ensures \\result.count == left.count + right.count
    public func joined(_ left: String, _ right: String) -> String { return left + right }
    """
  )
  #expect(dafny.contains("(left + right)"))
  #expect(try verifyWithDafny(dafny))
}

@Test
func checkedConcatenationCarriesTheCombinedLengthObligation() throws {
  let dafny = try emitDafny(
    """
    //@ pure
    //@ verify
    //@ requires left.count + right.count <= Int.max
    //@ ensures \\result.count == left.count + right.count
    public func joined(_ left: String, _ right: String) -> String { return left + right }
    """,
    integerModel: .swiftChecked
  )
  #expect(dafny.contains("ConcatString(left, right)"))
  #expect(dafny.contains("requires InInt64(|left| + |right|)"))
  #expect(try verifyWithDafny(dafny))
}

@Test
func isEmptyPrefixAndSuffixProveTheirMeanings() throws {
  let dafny = try emitDafny(
    """
    //@ pure
    //@ verify
    //@ ensures \\result == (name.count == 0)
    public func blank(_ name: String) -> Bool { return name.isEmpty }

    //@ pure
    //@ verify
    //@ ensures \\result
    public func greetsHello() -> Bool { return "hello world".hasPrefix("hello") }

    //@ pure
    //@ verify
    //@ ensures \\result
    public func endsWorld() -> Bool { return "hello world".hasSuffix("world") }

    //@ pure
    //@ verify
    //@ ensures !\\result
    public func notSuffix() -> Bool { return "hello world".hasSuffix("hello") }
    """
  )
  #expect(try verifyWithDafny(dafny))
}

@Test
func textOperationsRequireStringOperands() {
  let concat = resolve(
    """
    //@ pure
    //@ verify
    public func f(_ s: String, _ n: Int) -> String { return s + n }
    """
  )
  #expect(!concat.succeeded)

  let prefix = resolve(
    """
    //@ pure
    //@ verify
    public func f(_ values: [Int]) -> Bool { return values.hasPrefix(values) }
    """
  )
  #expect(!prefix.succeeded)
}

@Test
func integerAdditionIsUntouchedByTheConcatRule() throws {
  let dafny = try emitDafny(
    """
    //@ pure
    //@ verify
    //@ requires a >= 0 && b >= 0
    //@ ensures \\result == a + b
    public func summed(_ a: Int, _ b: Int) -> Int { return a + b }
    """
  )
  #expect(try verifyWithDafny(dafny))
}
