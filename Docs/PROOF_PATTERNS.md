# Practical Proof Patterns for LemmaSwift

This guide collects recurring verification patterns distilled from real multi-module Swift 6 case studies verified with LemmaSwift and Dafny 4.11 (`0` axioms / `0` `dafny audit` findings).

## 1. Standalone `proofFiles` for Deep Theorems

Use `proofFiles = ["Invariants.dfy"]` in `lemmaswift.toml` for multi-function algebraic, refinement, or distributed-system theorems (semilattice laws, data-structure refinement, compiler simulation, inductive cluster invariants).

- Generated `.dfy` files stay minimal and conflict-free across regenerations.
- `lemmaswift check`, `dafny audit <proofRoot>/dfyconfig.toml`, and `lemmaswift freshness` automatically include every file in `proofFiles`.
- Always gate CI with `dafny audit <proofRoot>/dfyconfig.toml` and assert `0 findings`.

## 2. Why `//@ pure` Emits Companion `lemma <name>_ensures`

`//@ pure` functions lower to transparent Dafny `function`s with `by method` implementations. Their `//@ ensures` clauses are emitted on a separate companion `lemma <name>_ensures(...)` rather than on the `function` header:

- Dafny frequently needs induction, case splits, or helper lemmas to prove postconditions of recursive pure functions; placing them on `lemma <name>_ensures` prevents unprovable function headers from blocking translation.
- Callers that need a recursive pure function's postcondition can prove or invoke `<name>_ensures` (or a dedicated lemma in `proofFiles`) explicitly.
- When chaining calls inside another `//@ pure` function (for example, `Rope.delete` calling `split` twice), prefer calling `split` on the original input whose preconditions are already in scope rather than chaining on an intermediate recursive result.

## 3. Working Cleanly with `swiftChecked` (64-Bit Overflow Safety)

Under `integerModel = "swiftChecked"`, every `Int` is `SwiftInt` (`[-2^63, 2^63 - 1]`) and every collection carries a cardinality bound (`|value| <= Int64.max`).

1. **Nonlinear products (`a * b`)**: Z3 does not automatically infer `0 <= a <= 1_000_000 && 0 <= b <= 1_000_000 ==> a * b <= 1_000_000_000_000`. Either state the product precondition directly (`//@ requires a * b <= 1_000_000_000_000`) and discharge it with a 6-line inductive `NonnegProductBound` lemma in `proofFiles`, or bound one factor by a constant.
2. **Recursive `//@ pure` array builders**: Because `SwiftArray<T>` only bounds `|res| <= Int64.max`, prepending `[head] + rec(tail)` inside a recursive `//@ pure` function needs a defensive capacity check (`if rest.count >= 100_000 { return rest }`) so `swiftChecked` can prove `1 + |rest| <= Int64.max` locally; your proof file can then prove the check is unreachable (`|rest| == |tail| + 1 < 100_000`).
3. **Dictionary merges**: `Dictionary.merging(_:uniquingKeysWith:)` automatically invokes `MapKeysUnionBound` under `swiftChecked`; callers only need `a.count + b.count <= ...` (any bound `<= Int64.max`).

## 4. Choosing `textProfile = "opaque"` vs `"asciiNoCR"`

- Default to **`textProfile = "opaque"`** whenever strings act as identifiers, keys, tags, commands, note bodies, or grapheme clusters. It models arbitrary Unicode (accents, CJK, emoji, `\r\n`) via canonical NFC scalar sequences with **zero caller premise** and **zero axioms**.
- Use **`textProfile = "asciiNoCR"`** only when you specifically need `.count`, `+`, `.hasPrefix`, or `.hasSuffix` and can enforce the ASCII/no-CR boundary premise.

## 5. Preventing SMT Timeouts in Large Proofs

1. **Avoid nested multi-case `switch` duplication**: In `//@ pure` functions, prefer `if isEmpty { return ... }` guards over nested `switch`es with shared multi-case arms, which duplicate the inner expression in the derived logical body.
2. **Isolate multi-branch inductive lemmas**: On lemmas with 6+ `match` arms or deep compositional simulations (e.g., AVL join or bytecode compiler simulation), add `{:isolate_assertions}` and explicit `return;` statements at the end of each branch. This splits one monolithic VC into independent millisecond-scale Z3 queries without adding any axioms.
3. **Never put `(==)` on ghost lemma type parameters**: Dafny 4.11 warns on `lemma Foo<T(==)>(...)` under `--allow-warnings=false`; write `lemma Foo<T>(...)` even when `T` instantiates a compiled `datatype Box<T(==)>`.
4. **Use index-quantified invariants for sequences**: Prefer `forall k :: 0 <= k < |xs| ==> P(xs[k])` over `forall x :: x in xs ==> P(x)` when lemmas index into `xs[i]`, so Z3 triggers immediately without extra membership assertions.
