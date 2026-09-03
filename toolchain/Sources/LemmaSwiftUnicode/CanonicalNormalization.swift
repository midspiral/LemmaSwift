// Canonical normalization (NFC), UAX #15, over Unicode scalars: full canonical decomposition,
// canonical ordering of combining marks, then canonical composition. Swift compares strings by
// canonical equivalence, which is equality of normal forms, so this is the toolchain's oracle for
// what `==` means on text — a versioned, conformance-tested summary that proofs name rather than
// re-prove. The conformance suite in LemmaSwiftUnicodeTests runs NormalizationTest.txt through it.

public enum CanonicalNormalization {
  public static func nfc(_ text: String) -> String {
    var output = String.UnicodeScalarView()
    for value in nfc(text.unicodeScalars.map(\.value)) {
      guard let scalar = Unicode.Scalar(value) else { continue }
      output.append(scalar)
    }
    return String(output)
  }

  public static func nfc(_ scalars: [UInt32]) -> [UInt32] {
    var decomposed = decompose(scalars)
    reorder(&decomposed)
    return compose(decomposed)
  }

  /// Full canonical decomposition: mappings apply recursively, Hangul arithmetically.
  static func decompose(_ scalars: [UInt32]) -> [UInt32] {
    var output: [UInt32] = []
    for scalar in scalars { appendDecomposition(of: scalar, to: &output) }
    return output
  }

  private static func appendDecomposition(of scalar: UInt32, to output: inout [UInt32]) {
    if Hangul.isSyllable(scalar) {
      output += Hangul.decompose(scalar)
    } else if let mapping = NormalizationTables.canonicalDecomposition(of: scalar) {
      for part in mapping { appendDecomposition(of: part, to: &output) }
    } else {
      output.append(scalar)
    }
  }

  /// Canonical ordering: every maximal run of non-starters is stably sorted by combining class.
  static func reorder(_ scalars: inout [UInt32]) {
    var runStart = 0
    while runStart < scalars.count {
      guard NormalizationTables.combiningClass(of: scalars[runStart]) != 0 else {
        runStart += 1
        continue
      }
      var runEnd = runStart
      while runEnd < scalars.count, NormalizationTables.combiningClass(of: scalars[runEnd]) != 0 {
        runEnd += 1
      }
      let sorted = scalars[runStart..<runEnd].enumerated().sorted { left, right in
        let (leftClass, rightClass) = (
          NormalizationTables.combiningClass(of: left.element),
          NormalizationTables.combiningClass(of: right.element)
        )
        return leftClass != rightClass ? leftClass < rightClass : left.offset < right.offset
      }
      scalars.replaceSubrange(runStart..<runEnd, with: sorted.map(\.element))
      runStart = runEnd
    }
  }

  /// Canonical composition, the standard's reference algorithm: each character composes with
  /// the last starter unless blocked — a character in between has class zero or at least its own.
  static func compose(_ scalars: [UInt32]) -> [UInt32] {
    guard var starter = scalars.first else { return [] }
    var output = [starter]
    var starterIndex = 0
    var lastClass = NormalizationTables.combiningClass(of: starter) == 0 ? 0 : 256
    for scalar in scalars.dropFirst() {
      let scalarClass = NormalizationTables.combiningClass(of: scalar)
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

  private static func primaryComposite(_ first: UInt32, _ second: UInt32) -> UInt32? {
    Hangul.compose(first, second) ?? NormalizationTables.primaryComposite(first, second)
  }
}
