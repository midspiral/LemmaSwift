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

@Test
func findsAPendingBodylessSlotUnderItsMarker() {
  let proof = """
    function sumTo(n: int): int
      requires (n >= 0)
    {
      sumTo_pure(n)
    }
    by method {
      return 0;
    }

    // lemmaswift: logical slot for sumTo; define it by adding its body below.
    function sumTo_pure(n: int): int
      requires (n >= 0)

    lemma sumTo_ensures(n: int)
      requires (n >= 0)
    {
    }
    """
  let slots = LogicalSlotScan.unfilledSlots(inProofText: proof)
  #expect(slots.count == 1)
  #expect(slots.first?.functionName == "sumTo_pure")
  #expect(slots.first?.parseable == true)
}

@Test
func aDefinedSlotNoLongerMatches() {
  let proof = """
    // lemmaswift: logical slot for sumTo; define it by adding its body below.
    function sumTo_pure(n: int): int
      requires (n >= 0)
      decreases n
    {
      if n == 0 then 0 else sumTo_pure(n - 1) + (n - 1)
    }
    """
  #expect(LogicalSlotScan.unfilledSlots(inProofText: proof).isEmpty)
}

@Test
func aDefinedSlotWithABlankLineBeforeItsBodyStaysDefined() {
  let proof = """
    // lemmaswift: logical slot for sumTo; define it by adding its body below.
    function sumTo_pure(n: int): int
      requires (n >= 0)

    {
      0
    }
    """
  #expect(LogicalSlotScan.unfilledSlots(inProofText: proof).isEmpty)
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
  let slots = LogicalSlotScan.unfilledSlots(inProofText: proof)
  #expect(slots.count == 1)
  #expect(slots.first?.parseable == false)
  #expect(slots.first?.functionName == "walked")
}
