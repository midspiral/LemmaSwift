// The parse stage for specification text: the `//@` annotation line grammar and the
// expression grammar it carries. These tests stop at the AST — nothing here resolves.

import Foundation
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
func preservesTypedQuantifierBinders() throws {
  let expression = try SpecificationParser().parse(
    "forall(index: nat, index < values.length ==> values[index] >= 0)"
  )

  #expect(expression.kind == .quantifier)
  #expect(expression.names == ["index"])
  #expect(expression.binderType == "nat")

  let nested = try SpecificationParser().parse(
    "forall(left: int, exists(right: nat, left <= right))"
  )
  #expect(nested.binderType == "int")
  #expect(nested.children.first?.binderType == "nat")
}

@Test
func parsesIntegerTypeRefinements() throws {
  let span = SourceSpan(
    file: "Example.swift",
    start: SourcePosition(utf8Offset: 0, line: 1, column: 1),
    end: SourcePosition(utf8Offset: 18, line: 1, column: 19)
  )
  let parsed = try AnnotationParser().parse(
    line: "//@ type index nat", placement: .bodyPrefix, span: span)
  let annotation = try #require(parsed)
  #expect(annotation.kind == .type)
  #expect(annotation.typeRefinement?.target == "index")
  #expect(annotation.typeRefinement?.type == .nat)

  #expect(throws: AnnotationParseError.self) {
    try AnnotationParser().parse(
      line: "//@ type index real", placement: .bodyPrefix, span: span)
  }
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
func foldsOnlyTheDirectSignedMinimumSpellingIntoALiteral() throws {
  for spelling in ["-9223372036854775808", "-9_223_372_036_854_775_808"] {
    let expression = try SpecificationParser().parse(spelling)
    #expect(expression.kind == .integerLiteral)
    #expect(expression.value == String(Int64.min))
  }

  let parenthesisedMagnitude = try SpecificationParser().parse("-(9223372036854775808)")
  #expect(parenthesisedMagnitude.kind == .unary)
  #expect(parenthesisedMagnitude.children.first?.value == "9223372036854775808")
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

private struct SharedSpecificationCorpus: Decodable {
  let schemaVersion: Int
  let cases: [SharedSpecificationCase]
}

private struct SharedSpecificationCase: Decodable {
  let id: String
  let source: String
  let implementations: [String]?
  let outcome: String
  let canonical: String?
}

@Test
func runsTheSharedSpecificationLanguageConformanceCorpus() throws {
  let repositoryRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
  let corpusURL = repositoryRoot
    .appending(path: "examples/Comparison/spec-language-conformance.json")
  let corpus = try JSONDecoder().decode(
    SharedSpecificationCorpus.self,
    from: Data(contentsOf: corpusURL)
  )
  #expect(corpus.schemaVersion == 1)

  let parser = SpecificationParser()
  for testCase in corpus.cases
  where testCase.implementations?.contains("lemmaswift") ?? true
  {
    switch testCase.outcome {
    case "accept":
      do {
        let expression = try parser.parse(testCase.source)
        let actual = canonicalSharedShape(expression)
        if actual != testCase.canonical {
          Issue.record(
            "Shared specification case '\(testCase.id)' produced '\(actual)', expected '\(testCase.canonical ?? "<missing>")'."
          )
        }
      } catch {
        Issue.record("Shared specification case '\(testCase.id)' was rejected: \(error)")
      }
    case "reject":
      do {
        _ = try parser.parse(testCase.source)
        Issue.record("Shared specification case '\(testCase.id)' was unexpectedly accepted.")
      } catch {
        // Rejection is the shared contract; diagnostic wording remains tool-specific.
      }
    default:
      Issue.record("Shared specification case '\(testCase.id)' has unknown outcome '\(testCase.outcome)'.")
    }
  }
}

/// A tool-neutral spelling of the common AST. Surface aliases normalize here because the two
/// source languages keep different native spellings while promising the same shared meaning.
private func canonicalSharedShape(_ expression: SpecificationExpression) -> String {
  let children = expression.children.map(canonicalSharedShape)
  switch expression.kind {
  case .identifier:
    return "identifier:\(expression.value ?? "")"
  case .integerLiteral:
    return "integer:\(expression.value ?? "")"
  case .stringLiteral:
    return "string:\(expression.value ?? "")"
  case .booleanLiteral:
    return "boolean:\(expression.value ?? "")"
  case .undefinedLiteral:
    return "undefined"
  case .result:
    return "result"
  case .unary:
    return "unary:\(expression.value ?? "")(\(children.joined(separator: ",")))"
  case .binary:
    return "binary:\(expression.value ?? "")(\(children.joined(separator: ",")))"
  case .memberAccess:
    let member = expression.value == "count" ? "length" : expression.value ?? ""
    return "member:\(member)(\(children.joined(separator: ",")))"
  case .subscriptAccess:
    return "subscript(\(children.joined(separator: ",")))"
  case .call:
    return "call(\(children.joined(separator: ",")))"
  case .conditional:
    return "conditional(\(children.joined(separator: ",")))"
  case .lambda:
    return "lambda:\(expression.names.joined(separator: ","))(\(children.joined(separator: ",")))"
  case .quantifier:
    let binder = expression.names.first ?? ""
    let binderType = expression.binderType ?? "int"
    return "quantifier:\(expression.value ?? "")(\(binder):\(binderType),\(children.joined(separator: ",")))"
  }
}
