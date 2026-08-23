# LemmaSwift

A verification toolchain for Swift. You write contracts as `//@` comments; `lemmaswift check`
proves them with [Dafny](https://dafny.org), or tells you which obligation it could not discharge.

```swift
//@ contract The guess number shown to the player, never past the last attempt.
//@ pure
//@ verify
//@ requires completed >= 0
//@ requires maximum > 0
//@ ensures \result >= 1
//@ ensures \result <= maximum
public static func attemptNumber(completed: Int, maximum: Int) -> Int {
  if completed >= maximum {
    return maximum
  } else {
    return completed + 1
  }
}
```

```
$ lemmaswift check
check: rendered example/Proofs/Core/.../WordGameAttemptRules.dfy [integer model: mathematical]
Dafny program verifier finished with 1 verified, 0 errors
check: verified by Dafny 4.11.0.
```

## What a successful check means

The exact claim depends on the module's integer model. The default is `mathematical`, chosen to keep
ordinary proofs close to LemmaScript:

- For every input satisfying the `//@ requires`, the mathematical translation satisfies every
  `//@ ensures` and proves modeled traps such as out-of-range indexing and division by zero absent.
- Ordinary `+`, `-`, `*`, and unary `-` use unbounded mathematical integers. Therefore the proof
  does **not** establish that the corresponding Swift execution cannot overflow. Its functional
  result applies to a Swift execution conditional on that execution not overflowing.

Set `integerModel = "swiftChecked"` for the stronger runtime claim. In that profile, every admitted
Swift integer value is bounded and executable trapping arithmetic adds an overflow obligation; a
successful check proves those operations do not overflow as well as proving the contract.

The setting is module-wide in `lemmaswift.toml`; omitting it selects `mathematical`:

```toml
[[modules]]
name = "Core"
sourceRoot = "Sources/Core"
proofRoot = "Proofs/Core"
integerModel = "mathematical" # or "swiftChecked"
```

Specification arithmetic stays mathematical in both profiles. A postcondition such as
`ensures \result == value + 1` describes a mathematical result; overflow checks come from the
Swift body that computes it.

Annotations may be written immediately above a declaration or at the uninterrupted beginning of
its body; the two placements compose. Loop invariants work both before the loop and at the start of
its body. Typed binders (`forall(index: nat, ...)`) and `//@ type index nat` use the same `int`/`nat`
verification types as LemmaScript. At a nested-loop boundary, body-prefix annotations belong to
the enclosing loop, matching LemmaScript; put the inner loop's annotations inside its body.

`//@ pure` keeps a declaration logically callable. Expression-shaped bodies emit as Dafny
functions, while imperative pure bodies emit as `function by method`; their postconditions use a
deterministically named `<function>_ensures` companion lemma.

Three things it deliberately does *not* say:

- **Nothing about calls that break your preconditions.** Those are outside the promise.
- **Nothing you did not write down.** The proof is only as strong as the contract.
- **Trusted parts stay trusted.** A `//@ extern` contract is assumed, not proved, which is why
  every generated proof lists them in its own header.

Within the selected profile, this is a claim about *your* Swift semantics rather than a
similar-looking program. Swift `/` truncates toward zero where Dafny's is Euclidean; indexing
traps; `==` on a struct is whatever conformance you wrote where Dafny's is structural. Each
difference is encoded, stated as an obligation, or refused. The one deliberate abstraction is the
mathematical profile's explicitly reported omission of overflow safety.

**[Docs/SEMANTIC_TRANSLATION.md](Docs/SEMANTIC_TRANSLATION.md)** is the document to read. It states
the first principles the translation follows, every place the two languages disagree, and what was
done about each.

## Documentation

| | |
|---|---|
| [SEMANTIC_TRANSLATION.md](Docs/SEMANTIC_TRANSLATION.md) | first principles, and how Swift becomes Dafny |
| [SUBSET.md](Docs/SUBSET.md) | what can be verified today, and what is refused |
| [ANNOTATIONS.md](Docs/ANNOTATIONS.md) | every `//@` directive and the specification dialect |
| [GEN.md](GEN.md) | generation roadmap and current implementation status |

## Commands

| | |
|---|---|
| `lemmaswift check` | resolve, lower, emit Dafny, and prove it. Exits zero only if every obligation was discharged. |
| `lemmaswift regen` | render the proofs without proving them |
| `lemmaswift freshness` | do the committed proofs still match their sources? |
| `lemmaswift extract` / `info` | inspect what the frontend sees, as JSON |

## Layout

```
toolchain/     the SwiftPM package: frontend, compiler, Dafny backend, CLI
examples/      small standalone Swift-to-Dafny verification examples
example/       a Wordle app carrying contracts, and the proofs generated from it
Docs/          the documentation above
scripts/       what CI runs
```

## Requirements

Swift 6.1 and Dafny 4.11.0 — the version is pinned, because a proof that verified under a
different prover is not evidence about this one.
