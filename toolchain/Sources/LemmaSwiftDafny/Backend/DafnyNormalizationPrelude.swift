// Canonical normalization as Dafny sees it under the unicodeNFC profile: an opaque `NFC`
// whose postconditions are the properties of canonical equivalence and the normal form of every
// literal the module spells. Nothing here is proved by Dafny — it is the trusted summary the
// header names, computed by the toolchain's conformance-tested implementation — which is why
// each fact is stated as narrowly as the proofs need and no property is recursive: `IsNFC`
// marks normal forms so idempotence is two plain facts, and concatenation congruence rides on
// `ConcatString` through an axiom lemma the wrapper invokes.

enum DafnyNormalizationPrelude {
  static func render(literals: [String: String]) -> String {
    var output = "ghost predicate {:axiom} IsNFC(s: string)\n\n"
    output += "function {:axiom} NFC(s: string): string\n"
    output += "  ensures IsNFC(NFC(s))\n"
    output += "  ensures IsNFC(s) ==> NFC(s) == s\n"
    output += "  ensures (|NFC(s)| == 0) <==> (|s| == 0)\n"
    // ASCII text has no decompositions and no composing pairs, so it is its own normal form —
    // the fact that lets an interpolated integer's rendering compare as expected.
    output += "  ensures IsASCII(s) ==> NFC(s) == s\n"
    // Keys are Dafny spellings — ASCII, one per scalar sequence — sorted so the same module
    // always renders the same text.
    for spelling in literals.keys.sorted() {
      guard let normalFormSpelling = literals[spelling] else { continue }
      output += "  ensures s == \(spelling) ==> NFC(s) == \(normalFormSpelling)\n"
    }
    output += "\nlemma {:axiom} NFCConcatCongruence(left: string, right: string)\n"
    output += "  ensures NFC(left + right) == NFC(NFC(left) + NFC(right))\n\n"
    return output
  }
}
