---
title: "What is LemmaSwift?"
description: "Swift functions with machine-checked contracts, translated to Dafny through a deliberately exact subset."
---

LemmaSwift is a verification toolchain for Swift. You write ordinary Swift and add `//@`
annotations that state what a function requires and guarantees. `lemmaswift check` translates the
selected code to Dafny and proves the contracts—or stops at the obligation it cannot establish.

The subset is deliberately explicit. When Swift and Dafny differ, LemmaSwift models the difference,
turns it into a proof obligation, or rejects the construct with a source location. Unsupported code
is never silently approximated.

## What it looks like

```swift
//@ contract Returns an attempt number between one and the configured maximum.
//@ pure
//@ verify
//@ requires completed >= 0
//@ requires maximum > 0
//@ ensures \result >= 1
//@ ensures \result <= maximum
func attemptNumber(completed: Int, maximum: Int) -> Int {
  if completed >= maximum {
    return maximum
  }
  return completed + 1
}
```

With a configured module, one command runs the complete loop:

```sh
lemmaswift check
```

The default mathematical integer model keeps proofs close to ordinary mathematics and does not
claim Swift overflow safety. The opt-in `swiftChecked` model adds finite-width runtime obligations.
Text semantics are selected separately through a named text profile.

## Where to start

- [Installation](/installation/) — build the source toolchain and check the pinned dependencies
- [How the loop works](/how-the-loop-works/) — contracts, generated proofs, and freshness
- [Hello, LemmaSwift](/tutorials/hello-lemmaswift/) — verify a small Swift function
- [Verified Swift subset](/subset/) — the exact acceptance and refusal boundary

For the proof claim itself, read [Semantic translation](/semantic-translation/). Maintainers can
start with the [toolchain architecture](/codebase-map/) and [design rationale](/design/).
