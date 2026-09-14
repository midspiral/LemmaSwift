import CryptoKit
import Foundation

// The versioned UAX #15/#29 algorithms below are retained from the prior model.
// JSON is a mechanical representation change, checked against pinned SHA-256s.
// These are verification semantics, not a substitute Swift lexer or resolver.
struct NormalizationData: Decodable, Sendable {
  let unicodeVersion: String
  let fingerprint: String
  let combiningClasses: [UInt32]
  let decompositions: [UInt32]
  let compositions: [UInt32]
}

enum UnicodeResources {
  private static let hashes = [
    "normalization-16.0.0.json": "0d78f08f1a6bdfcf8ebbc788c30a01684afa4dd1e32ad8bcfa4c0937a9d7f52a",
    "segmentation-16.0.0.json": "8440c4c62e8a822f73a20c88d61a4a787b4c754099b2c9d7dcaed78674e8ef5a",
    "segmentation-17.0.0.json": "bfa0a585c6c5fcf7f8d5ebc14176ee36da722e8d3cec65d8783dcb5474c1fee5",
    "NormalizationTest.txt": "d811971453e7075e1ad56fb1b301eece5aa80757b81f6156e74a1bfb3ae5ceb1",
    "GraphemeBreakTest-16.0.0.txt": "ee2b9354d270ac061b29f09662cafea06341d77e704b8cc6bd72aaeeda363cb5",
    "GraphemeBreakTest-17.0.0.txt": "e2d134d2c52919bace503ebb6a551c1855fe1a1faec18478c78fff254a1793ec",
  ]

  static func data(_ name: String) throws -> Data {
    guard let expected = hashes[name],
      let url = Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "resources") else {
      throw TranslationError("missing pinned Unicode resource: \(name)")
    }
    let bytes = try Data(contentsOf: url)
    let actual = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    guard actual == expected else { throw TranslationError("Unicode resource fingerprint mismatch: \(name)") }
    return bytes
  }

  private static let normalizationCache: Result<NormalizationData, Error> = Result {
    try JSONDecoder().decode(NormalizationData.self, from: data("normalization-16.0.0.json"))
  }
  private static let segmentationCache: Result<[SegmentationTables], Error> = Result {
    try ["16.0.0", "17.0.0"].map {
      try JSONDecoder().decode(SegmentationTables.self, from: data("segmentation-\($0).json"))
    }
  }
  static func normalization() throws -> CanonicalNormalization {
    CanonicalNormalization(tables: NormalizationTables(data: try normalizationCache.get()))
  }
  static func segmentation() throws -> [SegmentationTables] { try segmentationCache.get() }

  static func scalarString(_ scalars: [UInt32]) -> String {
    String(String.UnicodeScalarView(scalars.compactMap(Unicode.Scalar.init)))
  }

  static func stableClusters(_ value: String) throws -> [String] {
    let scalars = value.unicodeScalars.map(\.value)
    let answers = try segmentation().map { GraphemeSegmentation.clusters(scalars, tables: $0) }
    guard let answer = answers.first, answers.allSatisfy({ $0 == answer }) else {
      throw TranslationError("grapheme literal has version-dependent boundaries under Unicode 16 and 17")
    }
    return answer.map(scalarString)
  }

  struct GraphemeCase {
    let scalars: [UInt32]
    let clusters: [[UInt32]]
  }

  static func graphemeCases(_ version: String) throws -> [GraphemeCase] {
    let corpus = String(decoding: try data("GraphemeBreakTest-\(version).txt"), as: UTF8.self)
    return try corpus.split(separator: "\n").compactMap { line in
      let body = line.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)[0]
      let tokens = body.split(whereSeparator: \.isWhitespace)
      guard !tokens.isEmpty else { return nil }
      var clusters: [[UInt32]] = [], current: [UInt32] = []
      for token in tokens {
        if token == "÷" {
          if !current.isEmpty { clusters.append(current); current = [] }
        } else if token != "×" {
          guard let scalar = UInt32(token, radix: 16) else {
            throw TranslationError("invalid pinned grapheme corpus")
          }
          current.append(scalar)
        }
      }
      if !current.isEmpty { clusters.append(current) }
      return GraphemeCase(scalars: clusters.flatMap { $0 }, clusters: clusters)
    }
  }

  struct GraphemeReport: Sendable {
    let version: String
    let cases: Int
    let modelMismatches: Int
    let hostMismatches: Int
  }
  private static let graphemeCache: Result<[GraphemeReport], Error> = Result {
    try segmentation().map { table in
      let cases = try graphemeCases(table.unicodeVersion)
      let model = cases.filter { GraphemeSegmentation.clusters($0.scalars, tables: table) != $0.clusters }.count
      let host = cases.filter { item in
        scalarString(item.scalars).map { $0.unicodeScalars.map(\.value) } != item.clusters
      }.count
      return GraphemeReport(version: table.unicodeVersion, cases: cases.count,
        modelMismatches: model, hostMismatches: host)
    }
  }
  static func graphemeConformance() throws -> [GraphemeReport] { try graphemeCache.get() }

  static func requireSupportedGraphemeHost() throws -> String {
    let report = try graphemeConformance()
    guard report.allSatisfy({ $0.modelMismatches == 0 }) else {
      throw TranslationError("pinned grapheme algorithm failed its Unicode conformance corpus")
    }
    guard let matching = report.first(where: { $0.hostMismatches == 0 }) else {
      let details = report.map { "Unicode \($0.version): \($0.hostMismatches)/\($0.cases) mismatches" }.joined(separator: "; ")
      throw TranslationError("grapheme profile is unsupported by this Swift runtime (\(details)); refusing an unsound host/model claim")
    }
    return matching.version
  }

  static func normalizationConformance() throws -> (cases: Int, failures: Int, hostFailures: Int, fixedPoints: Int) {
    let normalizer = try normalization()
    let text = String(decoding: try data("NormalizationTest.txt"), as: UTF8.self)
    var cases = 0, failures = 0, hostFailures = 0, listed = Set<UInt32>()
    for line in text.split(separator: "\n") {
      let body = line.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)[0]
      guard !body.trimmingCharacters(in: .whitespaces).isEmpty, !body.hasPrefix("@") else { continue }
      let columns = body.split(separator: ";").prefix(5).map {
        $0.split(whereSeparator: \.isWhitespace).compactMap { UInt32($0, radix: 16) }
      }
      guard columns.count == 5 else { throw TranslationError("invalid pinned normalization corpus") }
      cases += 1
      if columns[0].count == 1 { listed.insert(columns[0][0]) }
      let expected = [columns[1], columns[1], columns[1], columns[3], columns[3]]
      for index in 0..<5 {
        if normalizer.nfc(columns[index]) != expected[index] { failures += 1 }
        if scalarString(columns[index]) != scalarString(expected[index]) { hostFailures += 1 }
      }
    }
    var fixedPoints = 0
    for scalar in UInt32(0)...0x10FFFF where Unicode.Scalar(scalar) != nil && !listed.contains(scalar) {
      fixedPoints += 1
      if normalizer.nfc([scalar]) != [scalar] { failures += 1 }
    }
    return (cases, failures, hostFailures, fixedPoints)
  }
}

struct NormalizationTables {
  let data: NormalizationData
  func combiningClass(of scalar: UInt32) -> Int {
    guard let row = rowIndex(for: scalar, in: data.combiningClasses, width: 2)
    else { return 0 }
    return Int(data.combiningClasses[row + 1])
  }

  /// The canonical decomposition mapping — one or two scalars — or nil for a scalar that is
  /// its own decomposition. Hangul syllables decompose arithmetically instead.
  func canonicalDecomposition(of scalar: UInt32) -> [UInt32]? {
    let table = data.decompositions
    guard let row = rowIndex(for: scalar, in: table, width: 3) else { return nil }
    let second = table[row + 2]
    return second == 0 ? [table[row + 1]] : [table[row + 1], second]
  }

  /// The primary composite of a pair, or nil when the pair does not compose.
  func primaryComposite(_ first: UInt32, _ second: UInt32) -> UInt32? {
    let table = data.compositions
    var low = 0
    var high = table.count / 3
    while low < high {
      let middle = (low + high) / 2
      let row = middle * 3
      if table[row] < first || (table[row] == first && table[row + 1] < second) {
        low = middle + 1
      } else {
        high = middle
      }
    }
    let row = low * 3
    guard row < table.count, table[row] == first, table[row + 1] == second else { return nil }
    return table[row + 2]
  }

  /// The row whose first column is `key`, in a table of fixed-width rows sorted on that column.
  private func rowIndex(for key: UInt32, in table: [UInt32], width: Int) -> Int? {
    var low = 0
    var high = table.count / width
    while low < high {
      let middle = (low + high) / 2
      if table[middle * width] < key { low = middle + 1 } else { high = middle }
    }
    let row = low * width
    return row < table.count && table[row] == key ? row : nil
  }
}

/// Hangul syllables, per the Unicode Standard's arithmetic (chapter 3, Conjoining Jamo).
enum Hangul {
  static let syllableBase: UInt32 = 0xAC00
  static let leadingBase: UInt32 = 0x1100
  static let vowelBase: UInt32 = 0x1161
  static let trailingBase: UInt32 = 0x11A7
  static let leadingCount: UInt32 = 19
  static let vowelCount: UInt32 = 21
  static let trailingCount: UInt32 = 28
  static let vowelTrailingCount = vowelCount * trailingCount
  static let syllableCount = leadingCount * vowelTrailingCount

  static func isSyllable(_ scalar: UInt32) -> Bool {
    scalar >= syllableBase && scalar < syllableBase + syllableCount
  }

  static func decompose(_ syllable: UInt32) -> [UInt32] {
    let index = syllable - syllableBase
    let leading = leadingBase + index / vowelTrailingCount
    let vowel = vowelBase + (index % vowelTrailingCount) / trailingCount
    let trailing = trailingBase + index % trailingCount
    return trailing == trailingBase ? [leading, vowel] : [leading, vowel, trailing]
  }

  /// L + V composes to an LV syllable; an LV syllable + T composes to LVT.
  static func compose(_ first: UInt32, _ second: UInt32) -> UInt32? {
    if first >= leadingBase, first < leadingBase + leadingCount,
      second >= vowelBase, second < vowelBase + vowelCount
    {
      return syllableBase + ((first - leadingBase) * vowelCount + (second - vowelBase)) * trailingCount
    }
    if isSyllable(first), (first - syllableBase) % trailingCount == 0,
      second > trailingBase, second < trailingBase + trailingCount
    {
      return first + (second - trailingBase)
    }
    return nil
  }
}

// Canonical normalization (NFC), UAX #15, over Unicode scalars: full canonical decomposition,
// canonical ordering of combining marks, then canonical composition. Swift compares strings by
// canonical equivalence, which is equality of normal forms, so this is the toolchain's oracle for
// what `==` means on text — a versioned, conformance-tested summary that proofs name rather than
// re-prove. The conformance suite in LemmaSwiftUnicodeTests runs NormalizationTest.txt through it.

struct CanonicalNormalization {
  let tables: NormalizationTables
  func nfc(_ text: String) -> String {
    var output = String.UnicodeScalarView()
    for value in nfc(text.unicodeScalars.map(\.value)) {
      guard let scalar = Unicode.Scalar(value) else { continue }
      output.append(scalar)
    }
    return String(output)
  }

  func nfc(_ scalars: [UInt32]) -> [UInt32] {
    var decomposed = decompose(scalars)
    reorder(&decomposed)
    return compose(decomposed)
  }

  /// Full canonical decomposition: mappings apply recursively, Hangul arithmetically.
  func decompose(_ scalars: [UInt32]) -> [UInt32] {
    var output: [UInt32] = []
    for scalar in scalars { appendDecomposition(of: scalar, to: &output) }
    return output
  }

  private func appendDecomposition(of scalar: UInt32, to output: inout [UInt32]) {
    if Hangul.isSyllable(scalar) {
      output += Hangul.decompose(scalar)
    } else if let mapping = tables.canonicalDecomposition(of: scalar) {
      for part in mapping { appendDecomposition(of: part, to: &output) }
    } else {
      output.append(scalar)
    }
  }

  /// Canonical ordering: every maximal run of non-starters is stably sorted by combining class.
  func reorder(_ scalars: inout [UInt32]) {
    var runStart = 0
    while runStart < scalars.count {
      guard tables.combiningClass(of: scalars[runStart]) != 0 else {
        runStart += 1
        continue
      }
      var runEnd = runStart
      while runEnd < scalars.count, tables.combiningClass(of: scalars[runEnd]) != 0 {
        runEnd += 1
      }
      let sorted = scalars[runStart..<runEnd].enumerated().sorted { left, right in
        let (leftClass, rightClass) = (
          tables.combiningClass(of: left.element),
          tables.combiningClass(of: right.element)
        )
        return leftClass != rightClass ? leftClass < rightClass : left.offset < right.offset
      }
      scalars.replaceSubrange(runStart..<runEnd, with: sorted.map(\.element))
      runStart = runEnd
    }
  }

  /// Canonical composition, the standard's reference algorithm: each character composes with
  /// the last starter unless blocked — a character in between has class zero or at least its own.
  func compose(_ scalars: [UInt32]) -> [UInt32] {
    guard var starter = scalars.first else { return [] }
    var output = [starter]
    var starterIndex = 0
    var lastClass = tables.combiningClass(of: starter) == 0 ? 0 : 256
    for scalar in scalars.dropFirst() {
      let scalarClass = tables.combiningClass(of: scalar)
      let composable = lastClass < scalarClass || lastClass == 0
      if composable, let composite = primaryComposite(starter, scalar) {
        output[starterIndex] = composite
        starter = composite
        continue
      }
      if scalarClass == 0 {
        starterIndex = output.count
        starter = scalar
      }
      lastClass = scalarClass
      output.append(scalar)
    }
    return output
  }

  private func primaryComposite(_ first: UInt32, _ second: UInt32) -> UInt32? {
    Hangul.compose(first, second) ?? tables.primaryComposite(first, second)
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
struct SegmentationTables: Decodable, Sendable {
  let unicodeVersion: String
  let fingerprint: String
  let breakPropertyRanges: [UInt32]
  let extendedPictographicRanges: [UInt32]
  let indicConjunctBreakRanges: [UInt32]


  enum CodingKeys: String, CodingKey {
    case unicodeVersion, fingerprint
    case breakPropertyRanges = "breakProperties"
    case extendedPictographicRanges = "extendedPictographic"
    case indicConjunctBreakRanges = "indicConjunctBreak"
  }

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

// Extended grapheme cluster segmentation, UAX #29 section 3.1, over Unicode scalars: the rules
// GB1–GB13 and GB999, including GB9c (Indic conjuncts) and GB11 (emoji ZWJ sequences), over the
// tables of one Unicode version. A Swift `Character` is one such cluster and `String.count`
// counts them, so this is the toolchain's oracle for both — a conformance-tested summary that
// proofs name. The conformance suite in LemmaSwiftUnicodeTests runs each supported version's
// GraphemeBreakTest.txt through it and checks the host Swift segments like one of them.

enum GraphemeSegmentation {
  static func count(_ text: String, tables: SegmentationTables) -> Int {
    clusters(text.unicodeScalars.map(\.value), tables: tables).count
  }

  static func clusters(_ text: String, tables: SegmentationTables) -> [String] {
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
  static func clusters(_ scalars: [UInt32], tables: SegmentationTables) -> [[UInt32]] {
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
