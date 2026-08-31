// The unfilled-slot scan behind check's pre-Dafny worklist (LS-02). The shape it hunts is the
// printer's own — consecutive `{`, `}`, `by method {` at column zero — which the additions-only
// invariant preserves verbatim until a hand-written definition is inserted between the braces.
// These pin both directions: every unfilled slot is found and named, and nothing that is not an
// unfilled slot — filled bodies, empty companion lemmas, plain functions — ever matches.

import Foundation
import Testing

@testable import LemmaSwiftWorkspace

@Test
func findsEveryUnfilledSlotInOrderAndNamesItsFunction() {
  let proof = """
    // header
    function walked(bound: int): int
      requires (bound >= 0)
    {
    }
    by method {
      var index: int := 0;
      return index;
    }

    function totaled(values: seq<int>): int
    {
    }
    by method {
      var total: int := 0;
      return total;
    }
    """
  let slots = LogicalSlotScan.unfilledSlots(inProofText: proof)
  #expect(slots.map(\.functionName) == ["walked", "totaled"])
  #expect(slots.map(\.line) == [3, 11])
}

@Test
func filledSlotsDoNotMatch() {
  let proof = """
    function walked(bound: int): int
    {
      bound
    }
    by method {
      return bound;
    }
    """
  #expect(LogicalSlotScan.unfilledSlots(inProofText: proof).isEmpty)
}

@Test
func emptyBodiesWithoutByMethodDoNotMatch() {
  // A companion lemma's empty body is legal Dafny and is not an authoring slot.
  let proof = """
    lemma walked_ensures(bound: int)
      ensures true
    {
    }

    function plain(value: int): int
    {
      value
    }
    """
  #expect(LogicalSlotScan.unfilledSlots(inProofText: proof).isEmpty)
}

@Test
func aHandWrittenEmptySlotIsStillAnUnfilledSlot() {
  // The shape is the meaning: however it got there, `{ } by method` is not parseable Dafny
  // until the logical body exists, and flagging it is the favor.
  let proof = """
    function custom(value: int): int
    {
    }
    by method {
      return value;
    }
    """
  #expect(LogicalSlotScan.unfilledSlots(inProofText: proof).map(\.functionName) == ["custom"])
}

@Test
func missingFunctionHeaderDegradesToAPlaceholderName() {
  let proof = """
    {
    }
    by method {
    }
    """
  #expect(
    LogicalSlotScan.unfilledSlots(inProofText: proof).map(\.functionName) == ["<unnamed>"])
}

// MARK: - The slot-function emission (LS-02 resolution)

private let generatedWithSlot = """
  function sumTo(n: int): int
    requires (n >= 0)
  {
    sumTo_pure(n)
  }
  by method {
    return 0;
  }

  function sumTo_pure(n: int): int
    requires (n >= 0)

  lemma sumTo_ensures(n: int)
    requires (n >= 0)
  {
  }
  """

@Test
func aSlotTheGeneratorDeclaredBodylessIsPendingUntilDefined() {
  let slots = LogicalSlotScan.unfilledSlots(
    inProofText: generatedWithSlot, generatedText: generatedWithSlot)
  #expect(slots.count == 1)
  #expect(slots.first?.functionName == "sumTo_pure")
  #expect(slots.first?.parseable == true)
}

@Test
func aDefinedSlotNoLongerMatches() {
  let filled = generatedWithSlot.replacingOccurrences(
    of: "function sumTo_pure(n: int): int\n  requires (n >= 0)\n",
    with: "function sumTo_pure(n: int): int\n  requires (n >= 0)\n  decreases n\n{\n  0\n}\n"
  )
  #expect(
    LogicalSlotScan.unfilledSlots(inProofText: filled, generatedText: generatedWithSlot).isEmpty)
}

@Test
func aDefinedSlotWithABlankLineBeforeItsBodyStaysDefined() {
  let filled = generatedWithSlot.replacingOccurrences(
    of: "function sumTo_pure(n: int): int\n  requires (n >= 0)\n",
    with: "function sumTo_pure(n: int): int\n  requires (n >= 0)\n\n{\n  0\n}\n"
  )
  #expect(
    LogicalSlotScan.unfilledSlots(inProofText: filled, generatedText: generatedWithSlot).isEmpty)
}

@Test
func aHumanAddedBodylessHelperIsNotASlot() {
  // Bodyless in the checked file, absent from the generated file: the author's own
  // declaration, not the generator's slot — never reported.
  let proof = generatedWithSlot + "\nfunction authored_pure(n: int): int\n"
  let slots = LogicalSlotScan.unfilledSlots(
    inProofText: proof, generatedText: generatedWithSlot)
  #expect(slots.map(\.functionName) == ["sumTo_pure"])
}

@Test
func generatedAxiomFunctionsAreNotSlots() {
  let generated = """
    function {:axiom} trusted(n: int): int
      requires (n >= 0)

    function walk_pure(n: int): int
    """
  let slots = LogicalSlotScan.unfilledSlots(inProofText: generated, generatedText: generated)
  #expect(slots.map(\.functionName) == ["walk_pure"])
}

@Test
func theLegacyEmptyBracesShapeIsReportedAsUnparseable() {
  let proof = """
    function walked(bound: int): int
    {
    }
    by method {
      return 0;
    }
    """
  let slots = LogicalSlotScan.unfilledSlots(inProofText: proof, generatedText: nil)
  #expect(slots.count == 1)
  #expect(slots.first?.parseable == false)
  #expect(slots.first?.functionName == "walked")
}
