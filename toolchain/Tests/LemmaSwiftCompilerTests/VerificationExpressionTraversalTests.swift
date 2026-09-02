// Pins Verification IR's canonical child order. Backend analyses may now recurse through this
// single surface, so every expression variant is represented here as a guard against omissions.

import LemmaSwiftCompiler
import Testing

@Test
func verificationExpressionChildrenCoverEveryVariantInCanonicalOrder() {
  for kind in traversalLeafKinds {
    #expect(traversalExpression(kind).directChildren.isEmpty)
  }

  for (kind, expectedNames) in traversalCompositeCases {
    #expect(traversalChildNames(of: kind) == expectedNames)
  }
}

private let traversalA = traversalMarker("a")
private let traversalB = traversalMarker("b")
private let traversalC = traversalMarker("c")
private let traversalRawCases = [
  VerificationRawEnumCase(constructorName: "Code.zero", rawValue: .integer(0))
]

private let traversalLeafKinds: [VerificationExpressionKind] = [
  .booleanLiteral(true), .integerLiteral(1), .nilLiteral, .variable("leaf"), .result,
  .stringLiteral("text"), .characterLiteral(65),
]

private let traversalCompositeCases: [(VerificationExpressionKind, [String])] = [
  (.optionalInjection(traversalA), ["a"]),
  (.sequenceLiteral([traversalA, traversalB]), ["a", "b"]),
  (.unary(operator: .negate, operand: traversalA), ["a"]),
  (
    .binary(
      operator: .add,
      left: traversalA,
      right: traversalB,
      requiresOverflowCheck: false,
      requiresNonZeroCheck: false
    ),
    ["a", "b"]
  ),
  (.sequenceCount(traversalA), ["a"]),
  (.subscriptAccess(sequence: traversalA, index: traversalB), ["a", "b"]),
  (
    .call(symbolID: "helper", kind: .verifiedFunction, arguments: [traversalA, traversalB]),
    ["a", "b"]
  ),
  (.quantifier(.forAll, binder: "i", binderType: .int, body: traversalA), ["a"]),
  (.fieldAccess(base: traversalA, field: "value"), ["a"]),
  (.text(.concat, operands: [traversalA, traversalB]), ["a", "b"]),
  (
    .sequenceQuantifier(.exists, sequence: traversalA, binder: "item", body: traversalB),
    ["a", "b"]
  ),
  (.constructor(name: "Pair", arguments: [traversalA, traversalB]), ["a", "b"]),
  (.enumRawValue(base: traversalA, cases: traversalRawCases), ["a"]),
  (.rawEnumInitialization(rawValue: traversalA, cases: traversalRawCases), ["a"]),
  (
    .dictionaryLiteral([
      VerificationDictionaryEntry(key: traversalA, value: traversalB),
      VerificationDictionaryEntry(key: traversalC, value: traversalA),
    ]),
    ["a", "b", "c", "a"]
  ),
  (.setLiteral([traversalA, traversalB]), ["a", "b"]),
  (
    .dictionaryLookup(dictionary: traversalA, key: traversalB, default: traversalC),
    ["a", "b", "c"]
  ),
  (.dictionaryLookup(dictionary: traversalA, key: traversalB, default: nil), ["a", "b"]),
  (.dictionaryKeys(traversalA), ["a"]),
  (.collectionContains(collection: traversalA, element: traversalB), ["a", "b"]),
]

private func traversalChildNames(of kind: VerificationExpressionKind) -> [String] {
  traversalExpression(kind).directChildren.compactMap { child in
    guard case .variable(let name) = child.kind else { return nil }
    return name
  }
}

private func traversalMarker(_ name: String) -> VerificationExpression {
  traversalExpression(.variable(name))
}

private func traversalExpression(_ kind: VerificationExpressionKind) -> VerificationExpression {
  VerificationExpression(
    kind: kind,
    type: .boundedInteger(bits: 64, signed: true),
    span: testSpan()
  )
}
