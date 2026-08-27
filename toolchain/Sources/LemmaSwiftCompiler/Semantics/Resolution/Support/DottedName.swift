// Lexical classification for names whose source spelling contains member qualification.
// Resolution must inspect the first component before a module-wide lookup, because a scoped
// generic parameter at that root shadows every same-named nominal declaration.

enum DottedName {
  static func root(of name: String) -> String? {
    name.split(separator: ".", maxSplits: 1).first.map(String.init)
  }
}
