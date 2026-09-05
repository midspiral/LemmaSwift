// UAX #29 conformance for the toolchain's extended grapheme cluster segmentation, on each
// supported Unicode version's own GraphemeBreakTest.txt (vendored, pinned by digest): every marked
// boundary is a boundary and every marked join is a join. The second oracle is Swift itself:
// `Character` is one extended grapheme cluster, so `Array(String)` must segment some supported
// version's whole corpus exactly as that version's model does — the differential a proof about
// `.count` leans on, and the check that the host runtime lies inside the supported range.

import Foundation
import Testing

@testable import LemmaSwiftUnicode

private struct BreakLine {
  let scalars: [UInt32]
  let expected: [[UInt32]]
  let lineNumber: Int
}

private func conformanceLines(for version: String) throws -> [BreakLine] {
  let url = try #require(
    Bundle.module.url(
      forResource: "GraphemeBreakTest-\(version)", withExtension: "txt", subdirectory: "Fixtures"))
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
func theSupportedVersionsArePinned() {
  #expect(UnicodeTables.segmentationVersions == ["16.0.0", "17.0.0"])
  #expect(UnicodeTables.segmentationFingerprints.allSatisfy { $0.count == 64 })
  #expect(Set(UnicodeTables.segmentationFingerprints).count == 2)
}

@Test(arguments: SegmentationTables.supported)
func graphemeBreakTestConformance(tables: SegmentationTables) throws {
  let lines = try conformanceLines(for: tables.unicodeVersion)
  #expect(lines.count > 500)
  let failures = lines.filter {
    GraphemeSegmentation.clusters($0.scalars, tables: tables) != $0.expected
  }
  #expect(failures.isEmpty, "\(tables): \(failures.prefix(5).map { "line \($0.lineNumber)" })")
}

@Test
func theHostSwiftSegmentsLikeASupportedVersion() throws {
  // Whichever version the host's `Character` boundaries match on that version's whole corpus
  // is the one this Swift's `.count` is faithful to; a host outside the range matches none.
  var report: [String] = []
  var agreeing: [String] = []
  for tables in SegmentationTables.supported {
    let disagreements = try conformanceLines(for: tables.unicodeVersion).filter {
      swiftClusters(of: $0.scalars) != GraphemeSegmentation.clusters($0.scalars, tables: tables)
    }
    if disagreements.isEmpty { agreeing.append(tables.unicodeVersion) }
    let first = disagreements.first.map { ", first at line \($0.lineNumber)" } ?? ""
    report.append("\(tables): \(disagreements.count) disagreements\(first)")
  }
  print("host Swift segments like Unicode \(agreeing)")
  #expect(!agreeing.isEmpty, "the host Swift segments like no supported Unicode version: \(report)")
}

@Test(arguments: SegmentationTables.supported)
func clustersPartitionTheText(tables: SegmentationTables) throws {
  for line in try conformanceLines(for: tables.unicodeVersion) {
    let clusters = GraphemeSegmentation.clusters(line.scalars, tables: tables)
    #expect(clusters.flatMap { $0 } == line.scalars)
    #expect(clusters.allSatisfy { !$0.isEmpty })
  }
}

@Test
func adversarialFixturesCountAsSwiftCounts() throws {
  // Every fixture segments alike under all supported versions, so the model must match the
  // host Swift whichever version it carries.
  let fixtures = [
    "cafe\u{301}", "\r\n", "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}",
    "\u{1F1FA}\u{1F1F8}\u{1F1FA}\u{1F1F8}", "\u{1F1FA}\u{1F1F8}\u{1F1FA}", "\u{2764}\u{FE0F}",
    "\u{0915}\u{094D}\u{0915}", "\u{0915}\u{094D}\u{200D}\u{0915}", "\u{1112}\u{1161}\u{11AB}",
    "\u{0E01}\u{0E33}", "\u{0600}a", "a\u{200D}b", "\u{1F469}\u{1F3FD}\u{200D}\u{1F680}",
    "x\u{300}\u{301}", "", "abc", "\u{301}",
  ]
  for fixture in fixtures {
    let scalars = Comment(rawValue: "\(fixture.unicodeScalars.map(\.value))")
    let clusters = try #require(GraphemeSegmentation.stableClusters(fixture), scalars)
    #expect(clusters.count == fixture.count, scalars)
    #expect(clusters == Array(fixture).map(String.init), scalars)
  }
}

@Test
func aLiteralTheVersionsSegmentDifferentlyIsUnstable() {
  // U+2701 lost Extended_Pictographic in Unicode 17, so GB11 no longer joins it across a ZWJ.
  let scissors = "\u{2701}\u{200D}\u{2701}"
  #expect(GraphemeSegmentation.stableClusters(scissors) == nil)
  #expect(GraphemeSegmentation.countsByVersion(scissors) == "16.0.0: 1, 17.0.0: 2")
  let couple = "\u{1F468}\u{200D}\u{1F469}"
  #expect(GraphemeSegmentation.stableClusters(couple) == [couple])
}

private func swiftClusters(of scalars: [UInt32]) -> [[UInt32]] {
  var view = String.UnicodeScalarView()
  for value in scalars { view.append(Unicode.Scalar(value)!) }
  return Array(String(view)).map { Array($0.unicodeScalars.map(\.value)) }
}
