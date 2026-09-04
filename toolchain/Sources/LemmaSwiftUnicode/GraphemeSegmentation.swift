// Extended grapheme cluster segmentation, UAX #29 section 3.1, over Unicode scalars: the rules
// GB1–GB13 and GB999, including GB9c (Indic conjuncts) and GB11 (emoji ZWJ sequences), over the
// tables of one Unicode version. A Swift `Character` is one such cluster and `String.count`
// counts them, so this is the toolchain's oracle for both — a conformance-tested summary that
// proofs name. The conformance suite in LemmaSwiftUnicodeTests runs each supported version's
// GraphemeBreakTest.txt through it and checks the host Swift segments like one of them.

public enum GraphemeSegmentation {
  public static func count(_ text: String, tables: SegmentationTables) -> Int {
    clusters(text.unicodeScalars.map(\.value), tables: tables).count
  }

  public static func clusters(_ text: String, tables: SegmentationTables) -> [String] {
    clusters(text.unicodeScalars.map(\.value), tables: tables).map { cluster in
      var view = String.UnicodeScalarView()
      for value in cluster {
        guard let scalar = Unicode.Scalar(value) else { continue }
        view.append(scalar)
      }
      return String(view)
    }
  }

  /// The clusters of a scalar sequence, in order; their concatenation is the input.
  public static func clusters(_ scalars: [UInt32], tables: SegmentationTables) -> [[UInt32]] {
    guard !scalars.isEmpty else { return [] }
    var output: [[UInt32]] = [[scalars[0]]]
    var state = BreakState(after: scalars[0], tables: tables)
    for scalar in scalars.dropFirst() {
      if state.isBoundary(before: scalar) {
        output.append([scalar])
      } else {
        output[output.count - 1].append(scalar)
      }
      state.advance(over: scalar)
    }
    return output
  }
}

/// What the rules need to remember about the text before a boundary: the previous scalar's
/// property, the run of regional indicators ending there (GB12–13), whether an emoji ZWJ
/// sequence is open (GB11), and whether an Indic conjunct is open (GB9c).
private struct BreakState {
  private let tables: SegmentationTables
  private var previous: GraphemeBreakProperty
  private var regionalIndicatorRun = 0
  private var pictographic = PictographicRun.none
  private var conjunct = ConjunctRun.none

  private enum PictographicRun { case none, extending, joined }
  private enum ConjunctRun { case none, consonant, linked }

  init(after scalar: UInt32, tables: SegmentationTables) {
    self.tables = tables
    previous = .other
    advance(over: scalar)
  }

  /// GB3–GB13 in order; GB999 otherwise.
  func isBoundary(before scalar: UInt32) -> Bool {
    let current = tables.breakProperty(of: scalar)
    if previous == .cr, current == .lf { return false }
    if [.control, .cr, .lf].contains(previous) || [.control, .cr, .lf].contains(current) {
      return true
    }
    if isHangulJoin(current) { return false }
    if current == .extend || current == .zwj || current == .spacingMark { return false }
    if previous == .prepend { return false }
    if conjunct == .linked, tables.indicConjunctBreak(of: scalar) == .consonant {
      return false
    }
    if pictographic == .joined, tables.isExtendedPictographic(scalar) { return false }
    if previous == .regionalIndicator, current == .regionalIndicator {
      return regionalIndicatorRun % 2 == 0
    }
    return true
  }

  /// GB6–GB8: L × (L|V|LV|LVT), (LV|V) × (V|T), (LVT|T) × T.
  private func isHangulJoin(_ current: GraphemeBreakProperty) -> Bool {
    switch previous {
    case .hangulL: [.hangulL, .hangulV, .hangulLV, .hangulLVT].contains(current)
    case .hangulLV, .hangulV: current == .hangulV || current == .hangulT
    case .hangulLVT, .hangulT: current == .hangulT
    default: false
    }
  }

  mutating func advance(over scalar: UInt32) {
    let property = tables.breakProperty(of: scalar)
    regionalIndicatorRun = property == .regionalIndicator ? regionalIndicatorRun + 1 : 0
    pictographic = nextPictographic(property, scalar: scalar)
    conjunct = nextConjunct(tables.indicConjunctBreak(of: scalar))
    previous = property
  }

  /// GB11: \p{Extended_Pictographic} Extend* ZWJ × \p{Extended_Pictographic}.
  private func nextPictographic(_ property: GraphemeBreakProperty, scalar: UInt32) -> PictographicRun {
    if tables.isExtendedPictographic(scalar) { return .extending }
    if pictographic == .extending, property == .extend { return .extending }
    if pictographic == .extending, property == .zwj { return .joined }
    return .none
  }

  /// GB9c: Consonant [Extend Linker]* Linker [Extend Linker]* × Consonant.
  private func nextConjunct(_ incb: IndicConjunctBreak) -> ConjunctRun {
    switch (conjunct, incb) {
    case (_, .consonant): .consonant
    case (.consonant, .linker), (.linked, .linker): .linked
    case (.consonant, .extend), (.linked, .extend): conjunct
    default: .none
    }
  }
}
