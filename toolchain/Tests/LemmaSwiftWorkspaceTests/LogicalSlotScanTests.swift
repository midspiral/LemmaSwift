// The pending-slot scan behind check's worklist (LS-02). What counts as a slot is the
// generator's own testimony: the bodyless non-axiom functions of the `.dfy.gen`, pending
// while the checked file leaves them bodyless. These pin both directions — every pending
// slot is found and named, and nothing else ever matches: defined slots, human-authored
// bodyless helpers, and generated `{:axiom}` trusted declarations.

import Foundation
import Testing

@testable import LemmaSwiftWorkspace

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
