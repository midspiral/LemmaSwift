// Lookups over the generated segmentation tables: a scalar's Grapheme_Cluster_Break property,
// whether it is Extended_Pictographic, and its Indic_Conjunct_Break class. Each table is a flat
// sorted array of disjoint ranges, so every question is one binary search. There is one value
// per Unicode version, because cluster boundaries have no cross-version stability guarantee:
// the grapheme profile is faithful to every version in `supported`, and admits a literal only
// when all of them segment it alike (see StableSegmentation.swift).

extension UnicodeTables {
  /// The Unicode versions whose segmentation tables the grapheme profile carries, oldest first.
  public static var segmentationVersions: [String] {
    SegmentationTables.supported.map(\.unicodeVersion)
  }

  /// One fingerprint per supported version, in the same order, for headers and freshness.
  public static var segmentationFingerprints: [String] {
    SegmentationTables.supported.map(\.fingerprint)
  }
}

/// Grapheme_Cluster_Break, UAX #29 table 2. Raw values are the generated table's codes.
enum GraphemeBreakProperty: UInt32 {
  case other = 0
  case cr = 1
  case lf = 2
  case control = 3
  case extend = 4
  case zwj = 5
  case regionalIndicator = 6
  case prepend = 7
  case spacingMark = 8
  case hangulL = 9
  case hangulV = 10
  case hangulT = 11
  case hangulLV = 12
  case hangulLVT = 13
}

/// Indic_Conjunct_Break, the property behind rule GB9c.
enum IndicConjunctBreak: UInt32 {
  case none = 0
  case consonant = 1
  case extend = 2
  case linker = 3
}

/// The segmentation tables of one Unicode version.
public struct SegmentationTables: Sendable {
  public let unicodeVersion: String
  public let fingerprint: String
  let breakPropertyRanges: [UInt32]
  let extendedPictographicRanges: [UInt32]
  let indicConjunctBreakRanges: [UInt32]

  /// Every version the grapheme profile is faithful to, oldest first. Adding a release means
  /// generating its tables, vendoring its GraphemeBreakTest.txt, and listing it here.
  public static let supported = [
    UnicodeSegmentationTables_16_0_0.tables, UnicodeSegmentationTables_17_0_0.tables,
  ]

  func breakProperty(of scalar: UInt32) -> GraphemeBreakProperty {
    GraphemeBreakProperty(rawValue: Self.value(of: scalar, in: breakPropertyRanges)) ?? .other
  }

  func isExtendedPictographic(_ scalar: UInt32) -> Bool {
    Self.value(of: scalar, in: extendedPictographicRanges) == 1
  }

  func indicConjunctBreak(of scalar: UInt32) -> IndicConjunctBreak {
    IndicConjunctBreak(rawValue: Self.value(of: scalar, in: indicConjunctBreakRanges)) ?? .none
  }

  /// The third column of the range containing `scalar`, or 0 when no range does.
  private static func value(of scalar: UInt32, in table: [UInt32]) -> UInt32 {
    var low = 0
    var high = table.count / 3
    while low < high {
      let middle = (low + high) / 2
      if table[middle * 3 + 1] < scalar { low = middle + 1 } else { high = middle }
    }
    let row = low * 3
    guard row < table.count, table[row] <= scalar, scalar <= table[row + 1] else { return 0 }
    return table[row + 2]
  }
}

extension SegmentationTables: CustomStringConvertible {
  public var description: String { "Unicode \(unicodeVersion)" }
}
