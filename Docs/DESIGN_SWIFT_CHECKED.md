# Design: Checked Integers, Bitwise Arithmetic, and Binary Data (`swiftChecked`)

> **Status:** Implemented  
> **Reference:** [SUBSET.md](SUBSET.md#integer-model), [SUBSET.md §Types](SUBSET.md#types), [SEMANTIC_TRANSLATION.md](SEMANTIC_TRANSLATION.md)  
> **Implementation:** [`tools/src/Core/dafny.swift`](../tools/src/Core/dafny.swift), [`tools/src/Core/dafny-support.swift`](../tools/src/Core/dafny-support.swift), [`tools/src/Frontend/expressions.swift`](../tools/src/Frontend/expressions.swift), [`tools/src/Frontend/expressions-stdlib.swift`](../tools/src/Frontend/expressions-stdlib.swift), [`tools/src/Core/transform.swift`](../tools/src/Core/transform.swift)  
> **Tests:** [`tools/test-verification.sh`](../tools/test-verification.sh), [`tools/fixtures/overflow.swift`](../tools/fixtures/overflow.swift), [`tools/fixtures/bitwise-shifts.swift`](../tools/fixtures/bitwise-shifts.swift), [`tools/fixtures/uint8.swift`](../tools/fixtures/uint8.swift)

---

## 1. Purpose and Proof Claim

LemmaSwift supports two per-module integer profiles in `lemmaswift.toml`:

| Entry point | Default `integerModel` | Meaning |
| --- | --- | --- |
| Unconfigured single-file `gen` / `check` | `swiftChecked` | Proves 64-bit Swift `Int` bounds, overflow freedom, and checked collection growth. |
| Configured module (omitting `integerModel`) | `swiftChecked` | Same 64-bit checked default; opt out explicitly with `integerModel = "mathematical"` for unbounded `int` on Swift `Int` (fixed-width types `UInt8`..`UInt64`, `Int32`, `Int64`, `UInt` remain range-checked in both models). |

For a module configured with `integerModel = "swiftChecked"`, a successful `lemmaswift check` establishes that for every call whose inputs satisfy the generated Swift-type obligations and the authored `requires` clauses:

1. every modeled executable arithmetic operation (`+`, `-`, `*`, unary `-`, `/`, `%`, conversions, shifts) stays within Swift's trapping domain;
2. every modeled non-overflow runtime trap (division by zero, `Int.min / -1`, out-of-bounds subscripting, inverted `Range`/`ClosedRange`, `Data` slice out-of-bounds, `T.random(in:)` on an empty range, `assert`/`precondition`/`fatalError`) is unreachable;
3. every returned value and mutated carrier satisfies its Swift type's validity invariants; and
4. the result satisfies all authored `ensures` clauses.

**Specifications are always mathematical** in both profiles: `//@ ensures \result == value + 1` states mathematical addition, while executable Swift bodies carry the checked obligations.

**Scope boundaries:** `swiftChecked` assumes a 64-bit Swift target (`SwiftCompiler.validateIntegerTarget` enforces this on `-target` arguments). It does not model heap/memory exhaustion, compiler bugs, `//@ extern` bodies, or `//@ assume` clauses (all of which remain visible to `dafny audit`).

---

## 2. Why ANF Statement Lowering Instead of Boundary-Only Subset Types

Swift `Int` values use the subset type `SwiftInt` (`-9223372036854775808 <= value <= 9223372036854775807`) at parameter, field, and return boundaries, paired with `InInt64` / `AsInt64` for conversions. Every executable arithmetic operation lowers through [`DafnyLowering.checkedInteger`](../tools/src/Core/transform.swift) into an ANF temporary with an explicit range assertion:

```dafny
var tmp0: int := (left + right);
assert -9223372036854775808 <= tmp0 <= 9223372036854775807;
```

Meanwhile, `DafnyContext.expression` in [`dafny.swift`](../tools/src/Core/dafny.swift) renders strictly mathematical expressions for specifications and `//@ pure` functions (there is no `execution: Bool` dual mode on expression emission).

### Rejected Alternative: Boundary-Only Subset Types

A Dafny subset type on parameters and return values alone (`type SwiftInt8 = x: int | -128 <= x <= 127`) is **unsound** for Swift's trapping semantics. Dafny verifies:

```dafny
function FinalRangeOnly(value: SwiftInt8): SwiftInt8
  requires value == 127
{
  (value + 1) - 1
}
```

even though Swift traps on the intermediate `value + 1` before subtracting `1`. Normalizing every executable subexpression—including short-circuit `&&`/`||`, `switch` expressions (`.matched`), and all `while` conditions—through `DafnyLowering` enforces every intermediate trap in Swift's left-to-right evaluation order without duplicating checked-arithmetic helper functions across the support prelude.

### Fixed-Width Integers (`UInt8`, `UInt16`, `UInt32`, `UInt64`, `Int32`, `Int64`, `UInt`)

Fixed-width integer types are emitted **on demand** by [`dafny-support.swift`](../tools/src/Core/dafny-support.swift) (via `DafnySupportNeeds.fixedInts`) with exact bit-width bounds, `.min`/`.max` constants, and checked helpers:

- **Arithmetic & division:** checked `+`, `-`, `*`, `/`, `%`, unary `-` (for signed types), and `advanced(by:)`. Division and remainder truncate toward zero (`JSTruncDiv` / `JSRem`), matching Swift rather than Dafny's Euclidean `/` and `%`.
- **Conversions:** `T(_:)` (trapping range precondition), `T(exactly:)` (returns `Option<T>` with no trap), and `T(bitPattern:)` (exact two's-complement bit reinterpretation between equal-width signed/unsigned types with zero axioms).
- **Overflow-reporting ops:** `addingReportingOverflow(_:)` and `subtractingReportingOverflow(_:)` return `(partialValue: T, overflow: Bool)` with exact modular wraparound semantics and zero axioms.

---

## 3. Zero-Axiom Pure-Arithmetic Bitwise and Shift Model

Fixed-width integers and `Int` support `&`, `|`, `^`, `<<`, and `>>` (plus compound assignments `&=`, `|=`, `^=`, `<<=`, `>>=`), requiring Swift's non-masking shift domain `0 <= shift < bitWidth` (masking shifts `&<<` / `&>>` remain outside the subset).

### Rejected Alternative: Dafny `bvN` (`bv16` / `bv32` / `bv64`) Casts

Earlier prototypes lowered bitwise operations through Dafny's fixed-width bitvectors (`(a as bv64 & b as bv64) as int`). In practice, bridging Dafny `int` ↔ `bvN` caused Z3 timeouts (30s+) on multi-byte shift-and-mask codecs (Base32, ASN.1 DER length decoding, LEB128 varints).

### Implemented Encoding

[`dafny-support.swift`](../tools/src/Core/dafny-support.swift) emits pure recursive arithmetic helpers on demand (`DafnySupportNeeds.bitwiseWidths`):

- `Pow2(n)` for exact powers of two,
- `BitAndNat`, `BitOrBounded`, `BitXorBounded`, and `BitShrNat` defined by structural recursion over bit width / quotient-remainder by 2,
- signed operands mapped explicitly through two's-complement unsigned representation (`v + Pow2(width)` when `v < 0`) and mapped back.

This gives exact bit semantics with **zero `{:axiom}` declarations** and verifies production bit-packing codecs in seconds.

---

## 4. Recursive Structural Validity Invariants

Under `swiftChecked` (and whenever any type carries a structural invariant such as `SwiftData` bounds, fixed-width fields, or `asciiNoCR` text), [`dafny.swift`](../tools/src/Core/dafny.swift) recursively propagates validity predicates through:

- `Optional<T>` (`v.Some? ==> Valid(v.value)`),
- `Result<T, E>` (validating `Ok.value` and `Err.error`),
- tuples `(A, B, ...)`,
- arrays, sets, and dictionaries (length `<= Int64Max` plus element/key/value validity),
- `struct` stored fields and `enum` case payloads — including recursive and mutually recursive datatypes via cycle-safe least predicates,
- loop-carried mutable locals (automatically injected as loop invariants, skipping uninitialized definite-init locals until initialized).

Parameters receive generated `requires`, results receive `ensures`, and calls transfer these facts without axioms.

---

## 5. `Foundation.Data`, `ArraySlice<T>`, `Range`, and `T.random(in:)`

Several non-integer traps share the same checked-model discipline and are emitted on demand in [`dafny-support.swift`](../tools/src/Core/dafny-support.swift):

1. **`Foundation.Data` with Sound Slice `startIndex`** (`DafnySupportNeeds.data`):
   - Modeled as `datatype SwiftData = MakeSwiftData(bytes: seq<SwiftUInt8>, startIndex: int)` with structural invariant `0 <= startIndex && startIndex + |bytes| <= Int64Max`.
   - `a == b` compares `a.bytes == b.bytes` (ignoring `startIndex`), matching Foundation's `Data.==`.
   - `data[i]` asserts `data.startIndex <= i < data.startIndex + |data.bytes|` and reads `data.bytes[i - data.startIndex]`.
   - Slicing (`data[lo..<hi]`, `data[..<hi]`, `data.dropFirst(k)`) preserves or advances `startIndex`, while fresh constructors (`Data()`, `Data(count:)`, `Data([...])`, `+`) reset `startIndex` to `0`.
   - **Why:** Modeling `Data` as a 0-based `seq<UInt8>` would be unsound on sliced `Data` values — a real source of iOS runtime crashes. Explicit `startIndex` both rejects 0-index slice bugs and verifies slice-safe decoders.

2. **Fail-Closed `ArraySlice<T>`**:
   - Partial-range array slices (`a[i...]`, `a[..<i]`) produce a distinct `.arraySlice(T)` IR type supporting `Array(slice)` and concatenation, while rejecting direct `slice[idx]` subscripting fail-closed so LemmaSwift never assumes `ArraySlice` is 0-indexed.

3. **`Range<T>` and `ClosedRange<T>`** (`DafnySupportNeeds.ranges`):
   - Modeled as `SwiftRange<T>` / `SwiftClosedRange<T>` with explicit construction bounds (`lo <= hi`), `.lowerBound`, `.upperBound`, and `.contains(_:)`. Inverted ranges trap in Swift and fail their Dafny precondition.

4. **Zero-Axiom `T.random(in:)`**:
   - `T.random(in: lo..<hi)` / `T.random(in: lo...hi)` asserts non-emptiness (`lo < hi` / `lo <= hi`) and lowers to Dafny's nondeterministic assign-such-that (`var r: T :| lo <= r < hi;`).
   - Requires **zero `{:axiom}` declarations** and proves postconditions universally over every possible runtime draw.

---

## 6. Evidence and Historical Audit Record

Positive and negative coverage lives in [`tools/test-verification.sh`](../tools/test-verification.sh) (covering intermediate overflow, `Int.min / -1`, division/remainder truncation signs, shift out-of-range, fixed-width bounds, `Data` slice-index counterexamples, `ArraySlice` raw-index rejection, and empty-range `random(in:)` traps). For the pre-migration `toolchain/` audit measurements and historical issue log (`SWC-001`..`SWC-007`), see the git history of this file prior to its move from the repository root.
