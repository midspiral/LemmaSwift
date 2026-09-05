// The grapheme text profile on a display budget: `.count` counts what a user sees — extended
// grapheme clusters — and `hasSuffix` compares Characters, as Swift does. This module selects
// `textProfile = "grapheme"`.

//@ pure
//@ verify
//@ ensures \result <==> title.count <= 12
public func fitsDisplay(_ title: String) -> Bool {
  return title.count <= 12
}

//@ pure
//@ verify
//@ ensures \result
public func flagIsOneCharacter() -> Bool {
  return "\u{1F1FA}\u{1F1F8}".count == 1
}

//@ pure
//@ verify
//@ ensures \result <==> name.hasSuffix(ending)
public func endsWith(_ name: String, _ ending: String) -> Bool {
  return name.hasSuffix(ending)
}
