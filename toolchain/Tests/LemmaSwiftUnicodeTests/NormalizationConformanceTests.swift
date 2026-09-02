// UAX #15 conformance for the toolchain's canonical normalization, on the Unicode Character
// Database's own NormalizationTest.txt (vendored, pinned by digest): for every test line,
// NFC(c1) == NFC(c2) == NFC(c3) == c2 and NFC(c4) == NFC(c5) == c4; and every scalar the file
// does not list as changing under normalization must be a fixed point. A second oracle is Swift
// itself: its `==` is canonical equivalence, so it must agree with equality of normal forms on
// the whole corpus — that differential is what lets a proof lean on this implementation.

import Foundation
import Testing

@testable import LemmaSwiftUnicode

private struct ConformanceLine {
  let columns: [[UInt32]]
  let lineNumber: Int
}

private func conformanceLines() throws -> (part1: Set<UInt32>, lines: [ConformanceLine]) {
  let url = try #require(Bundle.module.url(
      forResource: "NormalizationTest", withExtension: "txt", subdirectory: "Fixtures"))
  let text = try String(contentsOf: url, encoding: .utf8)
  var lines: [ConformanceLine] = []
  var part1: Set<UInt32> = []
  var inPart1 = false
  for (index, rawLine) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
    if rawLine.hasPrefix("@Part") {
      inPart1 = rawLine.hasPrefix("@Part1")
      continue
    }
    let body = rawLine.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
      .first.map(String.init) ?? ""
    let fields = body.split(separator: ";", omittingEmptySubsequences: false)
    guard fields.count >= 5 else { continue }
    let columns = try fields.prefix(5).map { field in
      try field.split(whereSeparator: \.isWhitespace).map { token in
        try #require(UInt32(token, radix: 16), "line \(index + 1): '\(token)' is not hex")
      }
    }
    if inPart1, columns[0].count == 1 { part1.insert(columns[0][0]) }
    lines.append(ConformanceLine(columns: columns, lineNumber: index + 1))
  }
  return (part1, lines)
}

@Test
func theTablesArePinned() {
  #expect(UnicodeTables.version == "16.0.0")
  #expect(UnicodeTables.fingerprint.count == 64)
  #expect(UnicodeTables.sourceDigests["UnicodeData.txt"]?.count == 64)
}

@Test
func normalizationTestConformance() throws {
  let (_, lines) = try conformanceLines()
  #expect(lines.count > 19_000)
  var failures: [String] = []
  for line in lines {
    let (c1, c2, c3, c4, c5) = (
      line.columns[0], line.columns[1], line.columns[2], line.columns[3], line.columns[4]
    )
    let expectations: [([UInt32], [UInt32])] = [
      (CanonicalNormalization.nfc(c1), c2), (CanonicalNormalization.nfc(c2), c2),
      (CanonicalNormalization.nfc(c3), c2), (CanonicalNormalization.nfc(c4), c4),
      (CanonicalNormalization.nfc(c5), c4),
    ]
    for (actual, expected) in expectations where actual != expected {
      failures.append("line \(line.lineNumber): got \(actual) expected \(expected)")
    }
  }
  #expect(failures.isEmpty, "\(failures.prefix(5))")
}

@Test
func everyUnlistedScalarIsAFixedPoint() throws {
  // Part 1 lists every scalar that changes under normalization; everything else must not.
  let (part1, _) = try conformanceLines()
  var failures = 0
  for value in UInt32(0)...0x10FFFF where !(0xD800...0xDFFF).contains(value) && !part1.contains(value) {
    if CanonicalNormalization.nfc([value]) != [value] { failures += 1 }
  }
  #expect(failures == 0)
}

@Test
func swiftEqualityIsEqualityOfNormalForms() throws {
  // Every column of a line is canonically equivalent to every other; Swift's `==` must say so
  // exactly when the normal forms agree — including across lines, where they mostly do not.
  let (_, lines) = try conformanceLines()
  var disagreements: [String] = []
  for (index, line) in lines.enumerated() {
    let strings = line.columns.map(string(of:))
    for (left, right) in [(0, 1), (2, 1), (3, 4), (0, 3)] {
      let swift = strings[left] == strings[right]
      let model = CanonicalNormalization.nfc(line.columns[left]) == CanonicalNormalization.nfc(line.columns[right])
      if swift != model { disagreements.append("line \(line.lineNumber): \(left)/\(right)") }
    }
    let other = lines[(index * 7919 + 13) % lines.count]
    let swift = strings[0] == string(of: other.columns[0])
    let model = CanonicalNormalization.nfc(line.columns[0]) == CanonicalNormalization.nfc(other.columns[0])
    if swift != model { disagreements.append("lines \(line.lineNumber)/\(other.lineNumber)") }
  }
  #expect(disagreements.isEmpty, "\(disagreements.prefix(5))")
}

@Test
func adversarialFixturesNormalizeAsSwiftCompares() {
  let pairs: [(String, String, Bool)] = [
    ("caf\u{E9}", "cafe\u{301}", true),
    ("\u{1112}\u{1161}\u{11AB}", "\u{D55C}", true),
    ("a\u{301}\u{323}", "a\u{323}\u{301}", true),
    ("\u{212B}", "\u{C5}", true),
    ("e\u{301}", "e", false),
    ("\r\n", "\n", false),
    ("\u{1F1FA}\u{1F1F8}", "\u{1F1FA}", false),
  ]
  for (left, right, expected) in pairs {
    #expect((left == right) == expected, "Swift: \(left.unicodeScalars.map(\.value))")
    let model = CanonicalNormalization.nfc(left) == CanonicalNormalization.nfc(right)
    #expect(model == expected, "model: \(left.unicodeScalars.map(\.value))")
  }
}

private func string(of scalars: [UInt32]) -> String {
  var view = String.UnicodeScalarView()
  for value in scalars { view.append(Unicode.Scalar(value)!) }
  return String(view)
}
