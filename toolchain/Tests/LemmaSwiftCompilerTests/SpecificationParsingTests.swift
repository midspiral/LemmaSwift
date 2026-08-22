// The parse stage for specification text: the `//@` annotation line grammar and the
// expression grammar it carries. These tests stop at the AST — nothing here resolves.

import LemmaSwiftCompiler
import Testing

@Test
func parsesCurrentQuantifierAndResultSyntax() throws {
  let expression = try SpecificationParser().parse(
    #"forall(i, 0 <= i && i < \result.letters.length ==> \result.letters[i].mark === "correct")"#
  )

  #expect(expression.kind == .quantifier)
  #expect(expression.value == "forall")
  #expect(expression.names == ["i"])
  #expect(expression.containsResult)
}

@Test
func parsesNestedArrowLambdas() throws {
  let expression = try SpecificationParser().parse(
    #"evaluations.some((evaluation) => evaluation.letters.some((entry) => entry.mark === "correct"))"#
  )

  #expect(expression.kind == .call)
  #expect(expression.children.contains { $0.kind == .lambda })
}

@Test
func rejectsResultOutsideEnsures() throws {
  let span = SourceSpan(
    file: "Example.swift",
    start: SourcePosition(utf8Offset: 0, line: 1, column: 1),
    end: SourcePosition(utf8Offset: 20, line: 1, column: 21)
  )

  #expect(throws: AnnotationParseError.self) {
    _ = try AnnotationParser().parse(
      line: "//@ requires \\result > 0",
      placement: .declarationLeading,
      span: span
    )
  }
}

/// The tree's shape without spans, which differ legitimately between two spellings of the same
/// thing — `nil` is shorter than `undefined`, and parentheses move every offset after them.
private func shape(_ expression: SpecificationExpression) -> String {
  let children = expression.children.map(shape).joined(separator: ",")
  return "\(expression.kind)(\(expression.value ?? ""))[\(children)]"
}

@Test
func acceptsNilAsWellAsUndefinedForAbsence() throws {
  // A Swift author writes `nil` on the next line of the same function; a contract ported from
  // LemmaScript says `undefined`. Both have to mean absence.
  let parser = SpecificationParser()
  let withNil = try parser.parse("value != nil")
  let withUndefined = try parser.parse("value != undefined")
  #expect(shape(withNil) == shape(withUndefined))
}

@Test
func acceptsReadableDecimalSeparators() throws {
  let expression = try SpecificationParser().parse("total <= 100_000_000")
  let literal = try #require(expression.children.last)

  #expect(literal.kind == .integerLiteral)
  #expect(literal.value == "100000000")
}

@Test
func rejectsMisplacedDecimalSeparators() {
  #expect(throws: SpecificationParseError.self) {
    try SpecificationParser().parse("value <= 100__000")
  }
  #expect(throws: SpecificationParseError.self) {
    try SpecificationParser().parse("value <= 100_")
  }
}

@Test
func refusesChainedComparisons() throws {
  // `a == b < c` would silently mean `a == (b < c)`. LemmaScript rejects it outright, so the
  // same text must not quietly become a different proposition here.
  #expect(throws: (any Error).self) { try SpecificationParser().parse("a == b < c") }
  #expect(throws: (any Error).self) { try SpecificationParser().parse("x < y < z") }
  // Parenthesised, the author has said which they meant.
  _ = try SpecificationParser().parse("a == (b < c)")
}

@Test
func associatesImplicationAndEquivalenceToTheRight() throws {
  // Identical contract text has to build the identical tree in both toolchains.
  let parser = SpecificationParser()
  #expect(shape(try parser.parse("a ==> b ==> c")) == shape(try parser.parse("a ==> (b ==> c)")))
  #expect(shape(try parser.parse("a <==> b <==> c")) == shape(try parser.parse("a <==> (b <==> c)")))
}
