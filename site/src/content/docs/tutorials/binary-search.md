---
title: "Proving Binary Search"
description: "Prove overflow freedom, soundness, completeness, termination, and an authored Dafny theorem for binary search in Swift."
---

This tutorial walks through a complete verification workflow for a real algorithm: binary search
over a sorted `[Int]` array. Along the way you will:

1. Specify full functional correctness (soundness, completeness, loop invariants, and termination).
2. Watch LemmaSwift's default `swiftChecked` model catch the classic 64-bit midpoint overflow bug.
3. Verify the fix and run `dafny audit` to confirm zero unverified assumptions.
4. Add an authored theorem in `.dfy` that proves uniqueness on strictly sorted arrays.
5. Add a second Swift function and verify that LemmaSwift preserves your authored proof across
   regeneration.
6. Compile and run the exact same Swift file natively with `swiftc`.

Prerequisites: [install `lemmaswift` and Dafny 4.11.0](/installation/), or complete
[Hello, LemmaSwift](/tutorials/hello-lemmaswift/) first.

## 1. Create the workspace

In a fresh directory outside any existing `lemmaswift.toml`, create `lemmaswift.toml`:

```toml
version = 1

[[modules]]
name = "SearchCore"
sourceRoot = "Sources/SearchCore"
proofRoot = "Proofs/SearchCore"
integerModel = "swiftChecked"
textProfile = "opaque"
```

Setting `integerModel = "swiftChecked"` (also the default) enforces Swift's 64-bit `Int` bounds
on every intermediate arithmetic operation. Setting `textProfile = "opaque"` avoids any ASCII
caller premise because this module only works on integers.

## 2. Write `binarySearch` with a classic bug

Create `Sources/SearchCore/BinarySearch.swift` with the standard midpoint formula `(lo + hi) / 2`:

```swift
//@ contract Binary search on a sorted array of integers.
//@ verify
//@ requires forall(i: int, forall(j: int, 0 <= i && i < j && j < values.count ==> values[i] <= values[j]))
//@ ensures \result != nil ==> 0 <= \result! && \result! < values.count && values[\result!] == target
//@ ensures \result == nil ==> forall(i: int, 0 <= i && i < values.count ==> values[i] != target)
func binarySearch(_ values: [Int], target: Int) -> Int? {
  var lo = 0
  var hi = values.count
  //@ invariant 0 <= lo && lo <= hi && hi <= values.count
  //@ invariant forall(i: int, 0 <= i && i < lo ==> values[i] < target)
  //@ invariant forall(i: int, hi <= i && i < values.count ==> values[i] > target)
  //@ decreases hi - lo
  while lo < hi {
    let mid = (lo + hi) / 2
    let value = values[mid]
    if value == target {
      return mid
    } else if value < target {
      lo = mid + 1
    } else {
      hi = mid
    }
  }
  return nil
}
```

Look closely at what the annotations state:

- **`//@ requires`** states that `values` is sorted in non-decreasing order.
- **First `//@ ensures`** (soundness): whenever a non-`nil` index is returned, it is in bounds and
  points to `target`.
- **Second `//@ ensures`** (completeness): whenever `nil` is returned, `target` does not appear
  anywhere in `values`.
- **The three `//@ invariant` clauses** record that `[lo, hi)` stays within `[0, values.count]`,
  every element before `lo` is strictly less than `target`, and every element from `hi` onward is
  strictly greater than `target`.
- **`//@ decreases hi - lo`** proves the loop strictly shrinks the search window on every iteration
  and therefore always terminates.

Now run:

```sh
lemmaswift check
```

Dafny rejects the function:

```text
lemmaswift: Dafny rejected module 'SearchCore':
Proofs/SearchCore/BinarySearch.dfy(30,40): Error: assertion might not hold [staged, not written to disk; Swift: binarySearch]
    > 30 | assert -9223372036854775808 <= tmp3 <= 9223372036854775807;
   |
30 |     assert -9223372036854775808 <= tmp3 <= 9223372036854775807;
   |                                         ^^

Dafny program verifier finished with 18 verified, 1 error
Note: on-disk proof files under 'Proofs/SearchCore' were not updated because verification failed; run 'lemmaswift check --emit-only' (or 'lemmaswift regen') to write the updated .dfy files before inspecting or editing proof hints.
```

That single failing assertion is the classic midpoint overflow bug: under `swiftChecked`, an array
length can be up to `Int.max`, so `lo + hi` can exceed `9223372036854775807` even though `lo`, `hi`,
and the mathematical midpoint all fit in 64 bits. Notice also that LemmaSwift tagged the location
as `[staged, not written to disk; Swift: binarySearch]` and refused to write or update any proof
files on disk because verification failed.

## 3. Fix the overflow and audit the proof

Replace the midpoint computation in `Sources/SearchCore/BinarySearch.swift`:

```swift
    let mid = lo + (hi - lo) / 2
```

Because `0 <= lo < hi <= values.count <= Int.max`, `hi - lo` is nonnegative and at most `Int.max`,
`(hi - lo) / 2` never divides by zero or overflows, and `lo + (hi - lo) / 2` stays strictly below
`hi <= Int.max`.

Run `check`, `freshness`, and `dafny audit`:

```sh
lemmaswift check
lemmaswift freshness
dafny audit Proofs/SearchCore/dfyconfig.toml
```

Expected output:

```text
check: SearchCore [swiftChecked, opaque]
Dafny program verifier finished with 19 verified, 0 errors
check: 6 artifact(s) updated; manifest .../Proofs/proof-manifest.json
Proof workspace is fresh (fresh Swift rendering matches recorded artifacts).
Dafny auditor completed with 0 findings
```

With **0 errors** and **0 audit findings**, Dafny has proved that `binarySearch`:

- terminates for every sorted array,
- never traps on integer overflow, division by zero, or out-of-bounds indexing (`values[mid]`), and
- satisfies both soundness and completeness.

## 4. Inspect the generated translation and add an authored theorem

Open `Proofs/SearchCore/BinarySearch.dfy.gen` to inspect the exact Dafny translation LemmaSwift
generated. Every emitted safety obligation is visible directly in the generated method:

```text
    var tmp3: int := (hi - lo);
    assert -9223372036854775808 <= tmp3 <= 9223372036854775807;
    var tmp4: int := 2;
    assert -9223372036854775808 <= tmp4 <= 9223372036854775807;
    assert tmp4 != 0;
    assert !(tmp3 == -9223372036854775808 && tmp4 == -1);
    var tmp5: int := JSTruncDiv(tmp3, tmp4);
    assert -9223372036854775808 <= tmp5 <= 9223372036854775807;
    var tmp6: int := (lo + tmp5);
    assert -9223372036854775808 <= tmp6 <= 9223372036854775807;
    var mid: SwiftInt := tmp6;
    assert 0 <= mid < |values|;
    var tmp7: SwiftInt := values[mid];
```

Never edit `.dfy.gen`. Instead, add theorems and helper lemmas to `Proofs/SearchCore/BinarySearch.dfy`,
keeping every generated line intact.

When `values` contains duplicates, `binarySearch` may return any matching index. When `values` is
*strictly* sorted (`values[i] < values[j]` for `i < j`), however, our specification alone implies
that if `values[k] == target`, `binarySearch` must return `Some(k)` — the unique matching index.

Append this theorem to the bottom of `Proofs/SearchCore/BinarySearch.dfy`:

```text
method BinarySearchFindsUniqueIndex(values: SwiftArray<SwiftInt>, target: SwiftInt, k: int) returns (idx: SwiftInt)
  requires forall i, j :: 0 <= i < j < |values| ==> values[i] < values[j]
  requires 0 <= k < |values| && values[k] == target
  ensures idx == k
{
  var res := binarySearch(values, target);
  assert res.Some?;
  idx := res.value;
}
```

Re-run `lemmaswift check` and `dafny audit Proofs/SearchCore/dfyconfig.toml`:

```sh
lemmaswift check
dafny audit Proofs/SearchCore/dfyconfig.toml
```

LemmaSwift verifies the additions-only structural gate (confirming no generated line was altered
and no bypass keyword like `assume` or `{:axiom}` was introduced), verifies all 21 obligations
with 0 errors, and `dafny audit` reports 0 findings.

## 5. Evolve the Swift code without losing your proof

Add a second verified function at the bottom of `Sources/SearchCore/BinarySearch.swift` that calls
`binarySearch`:

```swift
//@ contract Returns whether target appears in a sorted array.
//@ verify
//@ requires forall(i: int, forall(j: int, 0 <= i && i < j && j < values.count ==> values[i] <= values[j]))
//@ ensures \result <==> exists(i: int, 0 <= i && i < values.count && values[i] == target)
func containsSorted(_ values: [Int], target: Int) -> Bool {
  return binarySearch(values, target: target) != nil
}
```

Run:

```sh
lemmaswift check
lemmaswift freshness
dafny audit Proofs/SearchCore/dfyconfig.toml
```

LemmaSwift regenerates the `.dfy.gen` baseline with both `binarySearch` and `containsSorted`,
merges your authored `BinarySearchFindsUniqueIndex` theorem onto the new baseline, proves all 23
obligations (including the existential postcondition on `containsSorted`), and refreshes
`Proofs/proof-manifest.json` with 0 audit findings.

## 6. Run the exact same Swift code natively

Because `//@` annotations are plain Swift comments, the verified file compiles with `swiftc` with
zero runtime dependencies or overhead. Create `main.swift` beside `Sources/`:

```swift
let empty: [Int] = []
precondition(binarySearch(empty, target: 42) == nil)
precondition(!containsSorted(empty, target: 42))

let primes = [2, 3, 5, 7, 11, 13, 17]
precondition(binarySearch(primes, target: 2) == 0)
precondition(binarySearch(primes, target: 11) == 4)
precondition(binarySearch(primes, target: 17) == 6)
precondition(binarySearch(primes, target: 10) == nil)
precondition(containsSorted(primes, target: 13))
precondition(!containsSorted(primes, target: 14))

let dupes = [1, 4, 4, 4, 9]
if let idx = binarySearch(dupes, target: 4) {
  precondition(dupes[idx] == 4)
} else {
  preconditionFailure("expected to find 4")
}
print("Native Swift binary search checks passed.")
```

Compile and run:

```sh
swiftc Sources/SearchCore/BinarySearch.swift main.swift -o search-demo
./search-demo
```

## Next

- [Semantics & trust model](/semantics/) — what a passing check proves, representation invariants,
  and explicit trust boundaries
- [Annotations and contracts](/annotations/) — full reference for `requires`, `ensures`,
  `invariant`, `decreases`, `pure`, `opaque`, and `extern`
- [Verified Swift subset](/subset/) — structs, enums, `Data`, `UUID`, `Result`, typed `throws`,
  sets, dictionaries, and pure collection closures
- [Diagnostics](/diagnostics/) — how to read staged proof failures and merge conflicts
- [Signal-iOS with LemmaSwift (`midspiral/Signal-iOS-lemmaswift`)](https://github.com/midspiral/Signal-iOS-lemmaswift/tree/lemmaswift) —
  brownfield comments-only verification of 145 production declarations across 35 unmodified
  Signal-iOS Swift files ([results summary](https://github.com/midspiral/Signal-iOS-lemmaswift/blob/lemmaswift/README_LemmaSwift.md))
- [LemmaSwift Showcase (`midspiral/lemmaswift-showcase`)](https://github.com/midspiral/lemmaswift-showcase)
  *(soon to be public)* — 17 greenfield verified Swift 6 case studies and 16 macOS/iOS apps using
  this exact loop
