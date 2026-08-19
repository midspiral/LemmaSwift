// The token vocabulary shared by SpecificationLexer and SpecificationExpressionParser.
// Spans are byte offsets rather than String indices because the frontend re-anchors them
// by adding the annotation's own offset, which only works in bytes.

/// Tokens produced by `SpecificationLexer`, consumed by `SpecificationExpressionParser`.
/// `start`/`end` are byte offsets into the specification text.
struct SpecificationToken: Equatable {
  let kind: SpecificationTokenKind
  let start: Int
  let end: Int
}

enum SpecificationTokenKind: Equatable {
  case identifier(String)
  case integer(String)
  case string(String)
  case result
  case undefined
  case boolean(String)
  case symbol(String)
  case end
}
