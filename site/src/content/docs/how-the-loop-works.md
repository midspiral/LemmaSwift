---
title: "How the loop works"
description: "From compiler-resolved Swift contracts to Dafny and additions-only proof workspaces."
---

## 1. Contracts define the claim

`requires` clauses describe the admitted callers. `ensures` clauses describe the result. The
`\result` name exists only in postconditions.

```swift
//@ pure
//@ verify
//@ requires balance >= 0
//@ requires amount >= 0
//@ ensures amount <= balance ==> \result == balance - amount
//@ ensures amount > balance ==> \result == 0
func charge(balance: Int, amount: Int) -> Int {
  if amount > balance {
    return 0
  }
  return balance - amount
}
```

The annotations are comments to Swift. They add no runtime work. LemmaSwift typechecks the Swift
source and uses compiler-resolved bindings when translating the selected functions and contracts.

## 2. Start with a file, or select a configured module

Outside a configured workspace, `lemmaswift gen Charge.swift` prints Dafny and
`lemmaswift check Charge.swift` verifies it. Both direct-file mode and configured modules default
to `swiftChecked` integers and `asciiNoCR` text (set `integerModel = "mathematical"` to opt out of
64-bit `Int` overflow obligations). Direct-file mode does not maintain a generated/manual proof pair.

For a persistent proof workspace, configure modules in `lemmaswift.toml`. Within each module,
`sources` selects files whose annotations are interpreted; `compilationSources` can provide a
larger compiler context. All verification sources must also be compilation sources.

Naming a source path for a configured check selects its complete owning module. The module is
typechecked together, translated, and partitioned into source-owned Dafny files plus shared support.
It must contain at least one verified declaration.

## 3. Generated code and proof additions have different owners

For each emitted Dafny artifact, including shared support, LemmaSwift maintains a `.dfy.gen`
baseline and a `.dfy` proof file. Never edit `.dfy.gen`. Put helper lemmas and other proof additions
in `.dfy`; every generated line must remain unchanged and in order.

```sh
lemmaswift regen
lemmaswift check
lemmaswift freshness
```

`regen` renders the current Swift and merges additions onto the new baseline without invoking
Dafny. If it cannot safely place an addition, it reports a merge conflict instead of dropping the
proof. `check` performs the same planning and merge, verifies the planned module artifacts, and
only then writes them and the manifest. A failed proof does not commit that planned update.

`freshness` is read-only and does not invoke Dafny. It does typecheck and re-render the current
Swift, then compares the expected artifacts and manifest with the recorded files. Freshness is not
a substitute for verification.

## 4. Interpret success within the selected model

The supported prover is Dafny 4.11.0. A successful `check` establishes the generated obligations
for the selected code and its contracts, subject to the modeled semantics and any explicit
assumptions or handwritten proof additions.

Mathematical integers do not establish Swift overflow safety. Configured `swiftChecked` modules
add 64-bit `Int` obligations. The current frontend supports `asciiNoCR` (default) and `opaque`
(full canonical Unicode without length/concatenation premises) text profiles, plus standalone
authored `proofFiles` alongside generated `.dfy` units. Unsupported constructs stop translation
before a proof can be claimed.

A failure can mean a false contract, an unmet call precondition, a possible modeled trap, an
insufficient proof, a merge conflict, or unsupported Swift. The
[diagnostics guide](/architecture/#diagnostics) explains the current output.

## Next

- [Proving Binary Search](/tutorials/binary-search/) — walk through a complete proof workspace end-to-end
- [Semantics & trust model](/semantics/) — what a passing check proves and where the trust boundaries sit
- [Verified Swift subset](/subset/) — accepted constructs and explicit refusals
- [Architecture](/architecture/) — the compiler-to-Dafny pipeline, codebase map, and diagnostics
- [Design](/design/) — how value types, integers, strings, collections, and workspaces are modeled
- [CLI reference](/reference/cli/) — the commands in the loop
