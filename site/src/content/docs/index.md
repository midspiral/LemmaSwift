---
title: "What is LemmaSwift?"
description: "Swift functions with machine-checked contracts, translated to Dafny through a deliberately exact subset."
---

LemmaSwift is a verification toolchain for Swift. You write ordinary Swift and add `//@`
annotations that state what a function requires and guarantees. `lemmaswift check` translates the
selected code to Dafny and proves the contracts—or stops at the obligation it cannot establish.

The frontend uses Swift's compiler and SourceKit to resolve types and declarations, then translates
an explicit subset to Dafny. Unsupported code is rejected instead of being approximated.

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

For a standalone file outside a configured workspace:

```sh
lemmaswift gen Attempt.swift
lemmaswift check Attempt.swift
```

`gen` prints the generated Dafny; `check` verifies it. With a `lemmaswift.toml` configuration,
one command checks the selected modules and maintains their proof files:

```sh
lemmaswift check
```

Unconfigured direct-file translation uses `swiftChecked`, with 64-bit `Int` boundary and arithmetic
obligations. Configured modules default to `mathematical`, which does not claim Swift overflow
safety; set `integerModel = "swiftChecked"` to check those obligations. The current Swift frontend
supports the `asciiNoCR` text profile only: ASCII strings without carriage returns.

The supported subset includes arrays, optionals, and selected value-type declarations. `Set` and
`Dictionary` are not currently supported. See the [verified Swift subset](/subset/) for the full
boundary.

## Where to start

- [Installation](/installation/) — build the source toolchain and check the pinned dependencies
- [How the loop works](/how-the-loop-works/) — contracts, generated proofs, and freshness
- [Hello, LemmaSwift](/tutorials/hello-lemmaswift/) — verify a small Swift function
- [Verified Swift subset](/subset/) — the exact acceptance and refusal boundary

For the current implementation, read the [toolchain architecture](/codebase-map/). The
[design documents](/design/) preserve historical architecture and planned work; they are not the
current acceptance reference.
