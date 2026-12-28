---
title: "Hello, LemmaSwift"
description: "Verify a standalone Swift function, create a proof workspace, and see a false contract fail."
---

## Create a Swift file

In a new directory outside an existing configured workspace, create `Sources/Core/Clamp.swift`:

```swift
//@ contract Clamps a value to the inclusive interval.
//@ pure
//@ verify
//@ requires minimum <= maximum
//@ ensures \result >= minimum
//@ ensures \result <= maximum
func clamp(_ value: Int, minimum: Int, maximum: Int) -> Int {
  if value < minimum {
    return minimum
  }
  if value > maximum {
    return maximum
  }
  return value
}
```

## Verify the file

With the built `lemmaswift` binary and Dafny 4.11.0 on your `PATH`, run:

```sh
lemmaswift gen Sources/Core/Clamp.swift
lemmaswift check Sources/Core/Clamp.swift
```

`gen` prints the Dafny translation. `check` verifies it without keeping a proof workspace. The
function verifies because every return path produces a value in the required interval.

## Keep a proof workspace

Create `lemmaswift.toml` beside `Sources/`:

```toml
version = 1

[[modules]]
name = "Core"
sourceRoot = "Sources/Core"
proofRoot = "Proofs/Core"
integerModel = "swiftChecked"
textProfile = "asciiNoCR"
```

Now run:

```sh
lemmaswift check
```

LemmaSwift verifies the planned module artifacts, then writes the `Clamp.dfy.gen` / `Clamp.dfy` pair,
the shared support pair, and `dfyconfig.toml` under `Proofs/Core`. It records their inputs and hashes
in `Proofs/proof-manifest.json`.

Use `lemmaswift regen` to generate or merge without proving, and `lemmaswift freshness` to re-render
and check for drift without writing or invoking Dafny. Add proof material only to `.dfy`, leaving
the generated lines unchanged.

## See a false claim fail

Change the first postcondition from `>=` to `>`:

```swift
//@ ensures \result > minimum
```

Run `lemmaswift check` again. Dafny rejects the claim: when `value <= minimum`, the function returns
exactly `minimum`, not something greater. The failed check leaves the previous proof artifacts in
place; it does not make the changed source verified or fresh.

Restore `>=` and check again.

## What was proved?

Both the earlier unconfigured direct-file check and the configured module use `swiftChecked` by default, so supported executable `Int` operations are checked against 64-bit Swift `Int` bounds while specification arithmetic remains mathematical. This particular implementation performs only comparisons and returns, so no overflow side conditions arise; setting `integerModel = "mathematical"` explicitly opts a module into unbounded executable `Int` without overflow obligations.

## Next

- [Proving Binary Search](/tutorials/binary-search/) — prove a real algorithm with loop invariants, overflow checking, and an authored Dafny theorem
- [Annotations and contracts](/annotations/) — add invariants, decreases clauses, and assertions
- [Verified Swift subset](/subset/) — know which Swift forms can enter a proof
- [How the loop works](/how-the-loop-works/) — preserve proof additions as the source changes
