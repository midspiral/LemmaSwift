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
check: rendered example/Proofs/Core/.../WordGameAttemptRules.dfy
Dafny program verifier finished with 1 verified, 0 errors
check: verified by Dafny 4.11.0.
```

## What a successful check means

**If the check passes, then whenever you call the function the way you promised to, it will not
crash, and it will return what it promised.**

Precisely: for every input satisfying the `//@ requires` you wrote, the Swift function does not
trap — no integer overflow, no out-of-range index, no division by zero — and its result satisfies
every `//@ ensures` you wrote.

Three things it deliberately does *not* say:

- **Nothing about calls that break your preconditions.** Those are outside the promise.
- **Nothing you did not write down.** The proof is only as strong as the contract.
- **Trusted parts stay trusted.** A `//@ extern` contract is assumed, not proved, which is why
  every generated proof lists them in its own header.

That is a claim about *your* Swift, not about a similar-looking program, and holding it up is what
most of this codebase does. Swift's `Int` traps on overflow where Dafny's `int` is unbounded; `/`
truncates toward zero where Dafny's is Euclidean; `==` on a struct is whatever conformance you
wrote where Dafny's is structural. Each of those differences is encoded, stated as an obligation
you must discharge, or refused outright — never approximated.

**[Docs/SEMANTIC_TRANSLATION.md](Docs/SEMANTIC_TRANSLATION.md)** is the document to read. It states
the first principles the translation follows, every place the two languages disagree, and what was
done about each.

## Documentation

| | |
|---|---|
| [SEMANTIC_TRANSLATION.md](Docs/SEMANTIC_TRANSLATION.md) | first principles, and how Swift becomes Dafny |
| [SUBSET.md](Docs/SUBSET.md) | what can be verified today, and what is refused |
| [ANNOTATIONS.md](Docs/ANNOTATIONS.md) | every `//@` directive and the specification dialect |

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
