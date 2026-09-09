// Parses the canonical type spellings returned by SourceKit through the same structural
// adapter used for source-written type syntax.

import LemmaSwiftCompiler
import SwiftParser
import SwiftSyntax

public enum SwiftTypeReferenceParser {
  public static func parse(_ spelling: String) -> RawTypeReference? {
    let source = Parser.parse(source: "typealias __LemmaSwiftType = \(spelling)")
    guard !source.hasError,
      let item = source.statements.first,
      let alias = item.item.as(TypeAliasDeclSyntax.self)
    else { return nil }
    return TypeReferenceBuilder().build(alias.initializer.value)
  }
}
