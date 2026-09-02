// Lookups over the generated normalization tables. The tables are flat sorted arrays so the
// generated file stays a plain literal the compiler type-checks quickly; every question the
// algorithm asks — a scalar's combining class, its canonical decomposition, the primary
// composite of a pair — is a binary search here. Hangul syllables are not in any table: the
// standard derives them arithmetically, and so does this file.

public enum UnicodeTables {
  /// The Unicode version whose Character Database produced the tables.
  public static var version: String { UnicodeNormalizationTables.unicodeVersion }
  /// A fingerprint of the tables themselves, for headers and freshness.
  public static var fingerprint: String { UnicodeNormalizationTables.fingerprint }
  /// The SHA-256 of each UCD source file the generator read.
  public static var sourceDigests: [String: String] { UnicodeNormalizationTables.sourceDigests }
}

enum NormalizationTables {
  static func combiningClass(of scalar: UInt32) -> Int {
    guard let row = rowIndex(for: scalar, in: UnicodeNormalizationTables.combiningClasses, width: 2)
    else { return 0 }
    return Int(UnicodeNormalizationTables.combiningClasses[row + 1])
  }

  /// The canonical decomposition mapping — one or two scalars — or nil for a scalar that is
  /// its own decomposition. Hangul syllables decompose arithmetically instead.
  static func canonicalDecomposition(of scalar: UInt32) -> [UInt32]? {
    let table = UnicodeNormalizationTables.decompositions
    guard let row = rowIndex(for: scalar, in: table, width: 3) else { return nil }
    let second = table[row + 2]
    return second == 0 ? [table[row + 1]] : [table[row + 1], second]
  }

  /// The primary composite of a pair, or nil when the pair does not compose.
  static func primaryComposite(_ first: UInt32, _ second: UInt32) -> UInt32? {
    let table = UnicodeNormalizationTables.compositions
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
  private static func rowIndex(for key: UInt32, in table: [UInt32], width: Int) -> Int? {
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
