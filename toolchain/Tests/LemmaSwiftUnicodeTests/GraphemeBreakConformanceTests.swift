// UAX #29 conformance for the toolchain's extended grapheme cluster segmentation, on the Unicode
// Character Database's own GraphemeBreakTest.txt (vendored, pinned by digest): every marked
// boundary is a boundary and every marked join is a join. The second oracle is Swift itself:
// `Character` is one extended grapheme cluster, so `Array(String)` must segment the whole corpus
// exactly as the model does — the differential a proof about `.count` leans on.

import Foundation
import Testing

@testable import LemmaSwiftUnicode

private struct BreakLine {
  let scalars: [UInt32]
  let expected: [[UInt32]]
  let lineNumber: Int
}

private func conformanceLines() throws -> [BreakLine] {
  let url = try #require(
    Bundle.module.url(forResource: "GraphemeBreakTest", withExtension: "txt", subdirectory: "Fixtures"))
  let text = try String(contentsOf: url, encoding: .utf8)
  var lines: [BreakLine] = []
  for (index, rawLine) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
    let body = rawLine.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
      .first.map(String.init) ?? ""
    let tokens = body.split(whereSeparator: \.isWhitespace)
    guard tokens.count >= 3 else { continue }
    var scalars: [UInt32] = []
    var expected: [[UInt32]] = []
    for token in tokens {
      switch token {
      case "÷": if !(expected.last?.isEmpty ?? true) || expected.isEmpty { expected.append([]) }
      case "×": continue
      default:
        let scalar = try #require(UInt32(token, radix: 16), "line \(index + 1): '\(token)'")
        scalars.append(scalar)
        expected[expected.count - 1].append(scalar)
      }
    }
    lines.append(BreakLine(scalars: scalars, expected: expected.filter { !$0.isEmpty }, lineNumber: index + 1))
  }
  return lines
}

@Test
func theSegmentationTablesArePinned() {
  #expect(UnicodeSegmentationTables.unicodeVersion == "16.0.0")
  #expect(UnicodeTables.segmentationFingerprint.count == 64)
}

@Test
func graphemeBreakTestConformance() throws {
  let lines = try conformanceLines()
  #expect(lines.count > 600)
  var failures: [String] = []
  for line in lines where GraphemeSegmentation.clusters(line.scalars) != line.expected {
    failures.append("line \(line.lineNumber): got \(GraphemeSegmentation.clusters(line.scalars)) expected \(line.expected)")
  }
  #expect(failures.isEmpty, "\(failures.prefix(5))")
}

@Test
func swiftSegmentsTheCorpusIdentically() throws {
  // `Character` is the cluster; the pinned toolchain must agree with the model on every line.
  var disagreements: [String] = []
  for line in try conformanceLines() {
    let swift = Array(string(of: line.scalars)).map { Array($0.unicodeScalars.map(\.value)) }
    if swift != GraphemeSegmentation.clusters(line.scalars) {
      disagreements.append("line \(line.lineNumber): Swift \(swift)")
    }
  }
  #expect(disagreements.isEmpty, "\(disagreements.prefix(5))")
}

@Test
func clustersPartitionTheText() throws {
  for line in try conformanceLines() {
    let clusters = GraphemeSegmentation.clusters(line.scalars)
    #expect(clusters.flatMap { $0 } == line.scalars)
    #expect(clusters.allSatisfy { !$0.isEmpty })
  }
}

@Test
func adversarialFixturesCountAsSwiftCounts() {
  let fixtures = [
    "cafe\u{301}", "\r\n", "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}",
    "\u{1F1FA}\u{1F1F8}\u{1F1FA}\u{1F1F8}", "\u{1F1FA}\u{1F1F8}\u{1F1FA}", "\u{2764}\u{FE0F}",
    "\u{0915}\u{094D}\u{0915}", "\u{0915}\u{094D}\u{200D}\u{0915}", "\u{1112}\u{1161}\u{11AB}",
    "\u{0E01}\u{0E33}", "\u{0600}a", "a\u{200D}b", "\u{1F469}\u{1F3FD}\u{200D}\u{1F680}",
    "x\u{300}\u{301}", "", "abc", "\u{301}",
  ]
  for fixture in fixtures {
    #expect(GraphemeSegmentation.count(fixture) == fixture.count, "\(fixture.unicodeScalars.map(\.value))")
    #expect(GraphemeSegmentation.clusters(fixture) == Array(fixture).map(String.init), "\(fixture.unicodeScalars.map(\.value))")
  }
}

private func string(of scalars: [UInt32]) -> String {
  var view = String.UnicodeScalarView()
  for value in scalars { view.append(Unicode.Scalar(value)!) }
  return String(view)
}
