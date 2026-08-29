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
