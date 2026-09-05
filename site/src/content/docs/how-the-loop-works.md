---
title: "How the loop works"
description: "From Swift contracts to generated Dafny, additions-only proofs, and freshness checks."
---

Four ideas explain the LemmaSwift workflow.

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

The annotations are comments to Swift. They add no runtime work.

## 2. A configured module is the proof unit

LemmaSwift parses every selected Swift file in a configured module together. Each `//@ verify`
declaration is a proof root; reachable verified functions, trusted externs, and value types join the
same semantic graph. Naming one source path still selects its complete owning module.

That whole module is lowered once, then partitioned into source-owned proof files.

## 3. Generated code and proof additions have different owners

For each verified Swift source, LemmaSwift writes a `.dfy.gen` baseline and a matching `.dfy` proof
file. Never edit `.dfy.gen`. Human-authored helper lemmas and proof bodies belong in `.dfy`, whose
difference from the generated baseline must remain additions-only.

`lemmaswift regen` carries those additions onto newly generated text. `lemmaswift freshness` checks
source, dependency, support, configuration, generated, and proof hashes without invoking Dafny.

## 4. `check` makes the verification claim

```sh
lemmaswift check
```

`check` resolves and lowers the complete module, regenerates its proof workspace, then asks Dafny
4.11.0 to verify the explicit-input project. It succeeds only when every selected module verifies.

A failure can mean the implementation violates its contract, a caller has not established a
precondition, a modeled Swift trap remains possible, a proof slot needs an additions-only
definition, or the source uses syntax outside the verified subset.

## Next

- [Verified Swift subset](/subset/) — accepted constructs and explicit refusals
- [Semantic translation](/semantic-translation/) — exactly what successful verification means
- [CLI reference](/reference/cli/) — the commands in the loop
