// The invariant behind three bugs Dafny caught while this backend was written: wherever a Swift
// bound exists inside a value, the emitted Dafny has to restate it. These pin the traversal that
// now derives every obligation, including through the nestings that were never exercised.

import LemmaSwiftCompiler
@testable import LemmaSwiftDafny
import Testing

private let span = SourceSpan(
  file: "T.swift",
  start: SourcePosition(utf8Offset: 0, line: 1, column: 1),
  end: SourcePosition(utf8Offset: 1, line: 1, column: 2)
)

private func field(_ name: String, _ type: VerificationType) -> VerificationParameter {
  VerificationParameter(name: name, type: type, span: span)
}

/// A struct with one Int field and one field that is a sequence of Int.
private let datatypes: [String: [VerificationParameter]] = [
  "Row": [field("value", .boundedInteger(bits: 64, signed: true))],
  "Bag": [field("items", .sequence(.boundedInteger(bits: 8, signed: false)))],
]

private func positions(_ type: VerificationType) -> [String] {
  DafnyType.integerPositions(
    of: type,
    about: "subject",
    datatypes: datatypes,
    integerModel: .swiftChecked
  )
}

@Test
func aBoundedIntegerCarriesItsOwnRange() {
  #expect(positions(.boundedInteger(bits: 64, signed: true)) == ["InInt64(subject)"])
  #expect(positions(.boundedInteger(bits: 8, signed: false)) == ["InUInt8(subject)"])
}

@Test
func typesWithNoBoundsCarryNoObligation() {
  #expect(positions(.boolean).isEmpty)
  #expect(positions(.void).isEmpty)
  // A named type the module does not declare contributes nothing rather than silently claiming
  // the value is unconstrained — the emitter refuses to spell it at all.
  #expect(positions(.named("String")).isEmpty)
}

@Test
func aSequenceBoundsItsLengthAndEveryElement() {
  let result = positions(.sequence(.boundedInteger(bits: 64, signed: true)))
  #expect(result.contains("InInt64(|subject|)"))
  #expect(result.contains(
    "forall lemmaIndex0 :: 0 <= lemmaIndex0 < |subject| ==> InInt64(subject[lemmaIndex0])"))
}

@Test
func aStructBoundsEveryField() {
  #expect(positions(.named("Row")) == ["InInt64(subject.value)"])
}

@Test
func boundsReachThroughEveryNesting() {
  // Sequence of struct: the element's field must still be bounded, under the quantifier.
  let sequenceOfStructs = positions(.sequence(.named("Row")))
  #expect(sequenceOfStructs.contains("InInt64(|subject|)"))
  #expect(sequenceOfStructs.contains(
    "forall lemmaIndex0 :: 0 <= lemmaIndex0 < |subject| ==> InInt64(subject[lemmaIndex0].value)"))

  // Struct holding a sequence: the field's length and elements both.
  let structOfSequence = positions(.named("Bag"))
  #expect(structOfSequence.contains("InInt64(|subject.items|)"))
  #expect(structOfSequence.contains(
    "forall lemmaIndex0 :: 0 <= lemmaIndex0 < |subject.items| ==> InUInt8(subject.items[lemmaIndex0])"))

  // Optional of struct: guarded by the discriminator rather than asserted unconditionally.
  let optionalStruct = positions(.optional(.named("Row")))
  #expect(optionalStruct == ["subject.Some? ==> InInt64(subject.value.value)"])
}

@Test
func everyTypeThatCanHoldAnIntegerProducesAnObligation() {
  // The guard against the bug returning: if a form can reach a bounded integer, it must say so.
  // A new type form fails to compile in the traversal, and lands here if it forgets its bounds.
  let integer = VerificationType.boundedInteger(bits: 64, signed: true)
  let carriers: [VerificationType] = [
    integer,
    .sequence(integer),
    .optional(integer),
    .named("Row"),
    .sequence(.named("Row")),
    .optional(.named("Row")),
    .named("Bag"),
    .sequence(.sequence(integer)),
    .optional(.sequence(integer)),
  ]
  for type in carriers {
    #expect(
      !positions(type).isEmpty,
      "a value of \(DafnyType.description(of: type)) can hold a bounded integer and must be constrained"
    )
  }
}

@Test
func nestedSequencesBindADistinctIndexAtEachDepth() {
  // One shared binder let the inner quantifier shadow the outer, so `[[Int]]` constrained only
  // `rows[i][i]` — the diagonal — and left every other element unbounded. Silent, and exactly the
  // class of gap this traversal exists to prevent.
  let nested = VerificationType.sequence(.sequence(.boundedInteger(bits: 64, signed: true)))
  let result = DafnyType.integerPositions(
    of: nested,
    about: "rows",
    integerModel: .swiftChecked
  )
  let innermost = result.last ?? ""

  #expect(innermost.contains("lemmaIndex0"))
  #expect(innermost.contains("lemmaIndex1"))
  #expect(!innermost.contains("rows[lemmaIndex0][lemmaIndex0]"))
  #expect(innermost.contains("rows[lemmaIndex0][lemmaIndex1]"))
}

@Test
func stringsExcludeCarriageReturnNotJustNonASCII() {
  // "a\r\nb" is 3 Swift Characters and 4 Dafny chars, and every scalar is ASCII — so admitting CR
  // would make `s.count == |s|` false for a string the obligation accepted.
  let positions = DafnyType.integerPositions(
    of: .string,
    about: "text",
    integerModel: .swiftChecked
  )
  let elementBound = positions.last ?? ""
  #expect(elementBound.contains("< 128"))
  #expect(elementBound.contains("!= 13"))
}

@Test
func mathematicalModeOmitsRangeBoundsButKeepsStringRestrictions() {
  let integer = VerificationType.boundedInteger(bits: 64, signed: true)
  #expect(
    DafnyType.integerPositions(
      of: integer,
      about: "value",
      integerModel: .mathematical
    ).isEmpty
  )
  #expect(
    DafnyType.integerPositions(
      of: .sequence(integer),
      about: "values",
      integerModel: .mathematical
    ).isEmpty
  )

  let stringPositions = DafnyType.integerPositions(
    of: .string,
    about: "text",
    integerModel: .mathematical
  )
  #expect(!stringPositions.contains { $0.contains("InInt64") })
  #expect(stringPositions.contains { $0.contains("< 128") && $0.contains("!= 13") })
}

@Test
func rangeClausesKeepSiblingBoundsOutsideSequenceQuantifiers() {
  let type = VerificationType.named("Envelope")
  let fields = [
    "Envelope": [
      field("items", .sequence(.boundedInteger(bits: 8, signed: false))),
      field("next", .boundedInteger(bits: 64, signed: true)),
    ]
  ]
  let clauses = DafnyType.rangeObligations(
    for: type,
    about: "subject",
    datatypes: fields,
    integerModel: .swiftChecked
  )

  #expect(clauses.count == 3)
  #expect(clauses[0] == "(InInt64(|subject.items|))")
  #expect(clauses[1].contains("forall lemmaIndex0"))
  #expect(clauses[2] == "(InInt64(subject.next))")
}

@Test
func predicatesAreDeclaredForIntegersReachedThroughAStruct() {
  // `integerPositions` recurses into a datatype's fields. Without the same recursion here, a
  // signature could require `InInt64(p.value)` while the prelude never defined `InInt64`.
  let types = DafnyType.integerTypes(in: .named("Row"), datatypes: datatypes)
  #expect(types.contains(DafnyIntegerType(bits: 64, isSigned: true)))
}
