---
title: "Hello, LemmaSwift"
description: "Configure one Swift module, verify a small function, and see a false contract fail."
---

## Create the module

In a new directory, create `Sources/Core/Clamp.swift`:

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

Note the two consecutive `if` statements. An `else if` chain is outside the verified subset and is
refused with `semantic.if.else-if`; write consecutive `if`s or a nested `else { if … }` instead.

Create `lemmaswift.toml` beside `Sources/`:

```toml
version = 1

[[modules]]
name = "Core"
sourceRoot = "Sources/Core"
proofRoot = "Proofs/Core"
integerModel = "mathematical"
textProfile = "asciiNoCR"
```

## Check it

With the built `lemmaswift` binary on your `PATH`, run:

```sh
lemmaswift check
```

LemmaSwift creates the generated/manual Dafny pair under `Proofs/Core`, writes the module's explicit
`dfyconfig.toml` and manifest, and runs Dafny. The function verifies because every return path
produces a value in the required interval.

## See a false claim fail

Change the first postcondition from `>=` to `>`:

```swift
//@ ensures \result > minimum
```

Run `lemmaswift check` again. Dafny rejects the claim: when `value <= minimum`, the function returns
exactly `minimum`, not something greater.

Restore `>=` and check again.

## What was proved?

The module uses the mathematical integer model, so the contract is proved over unbounded integer
arithmetic and does not claim Swift overflow safety. This particular implementation performs only
comparisons and returns, so it introduces no arithmetic-overflow gap. Selecting `swiftChecked`
would add the general 64-bit Swift `Int` boundary obligations.

## Next

- [Annotations and contracts](/annotations/) — add invariants, decreases clauses, assertions, and
  trusted boundaries
- [Verified Swift subset](/subset/) — know which Swift forms can enter a proof
- [How the loop works](/how-the-loop-works/) — preserve proof additions as the source changes
