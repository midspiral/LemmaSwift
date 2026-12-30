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

Both direct-file translation and configured modules default to `swiftChecked`, with 64-bit `Int`
boundary and arithmetic obligations; set `integerModel = "mathematical"` explicitly to opt into
unbounded mathematical `Int` without Swift overflow safety. Modules choose between
`textProfile = "asciiNoCR"` (ASCII without `\r`, with `.count`, `+`, `.hasPrefix`, `.hasSuffix`)
and `textProfile = "opaque"` (arbitrary Unicode with canonical NFC equality and zero caller premise).

The Value-Semantics Core supports `Int`, checked fixed-width integers (`UInt8`–`UInt64`,
`Int32`, `Int64`, `UInt`) with bitwise/shift ops, `Bool`, `Foundation.Data` (preserving slice
`startIndex`), `Foundation.UUID`, `Range`/`ClosedRange`, `String` (`asciiNoCR` and `opaque`),
`Optional`, `Result<T, E>`, Swift 6 typed `throws(E)` and untyped `throws` (`any Error`),
tuples, `Array`, `Set`, `Dictionary`, pure inline collection closures (`map`, `compactMap`,
`filter`, `reduce`, `zip.map`, …), `for`/`while` loops, and generic or recursive `struct`/`enum`
value types with initializers, methods, verified computed properties, audited `//@ extern` /
`//@ extern opaque` boundaries, `stubModules` isolation, and synthesized `Equatable` / `Hashable`.
See the [verified Swift subset](/subset/) for the exact boundary.

## Real-world examples

- **Brownfield (in-place, comments-only):** [Signal-iOS with LemmaSwift (`midspiral/Signal-iOS-lemmaswift`)](https://github.com/midspiral/Signal-iOS-lemmaswift/tree/lemmaswift) ([results summary](https://github.com/midspiral/Signal-iOS-lemmaswift/blob/lemmaswift/README_LemmaSwift.md)) — 23 `swiftChecked` modules verifying 145 production declarations across 35 unmodified Signal-iOS files (1,055 proof obligations, 0 executable Swift lines modified, 7 real production bugs/crashes surfaced).
- **Greenfield showcase *(soon to be public)*:** [LemmaSwift Showcase (`midspiral/lemmaswift-showcase`)](https://github.com/midspiral/lemmaswift-showcase) — 17 end-to-end verified Swift 6 + Dafny 4.11 case studies (8,356 proof obligations, 0 `dafny audit` findings, and 16 runnable macOS/iOS SwiftUI apps, including CRDTs, AVL Ropes, Raft, Ledger + Order Book, Bytecode Compiler, Wire Codec, DPLL SAT, Regex, Red-Black Trees, Password Vault, Spreadsheet, TalkTimer, and KitchenScale).

## Where to start

- [Installation](/installation/) — build the source toolchain and check the pinned dependencies
- [Get Started](/get-started/) — set up an iOS repo, `lemmaswift.toml`, and `AGENTS.md` rules for coding agents
- [How the loop works](/how-the-loop-works/) — contracts, generated proofs, and freshness
- [Hello, LemmaSwift](/tutorials/hello-lemmaswift/) — verify a small Swift function
- [Proving Binary Search](/tutorials/binary-search/) — prove overflow freedom, soundness, completeness, and an authored Dafny theorem end-to-end
- [Verified Swift subset](/subset/) — the exact acceptance and refusal boundary

Read [semantics & trust model](/semantics/) for the formal proof claim and trust boundaries,
[semantic translation](/semantic-translation/) for the proof models, and
[toolchain architecture](/codebase-map/) for the implementation flow.
