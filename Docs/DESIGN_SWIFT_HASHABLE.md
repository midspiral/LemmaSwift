# Design: `Equatable`, `Hashable`, Keyed Collections, and Pure Collection Closures

> **Status:** Partially Implemented (synthesized `Equatable`/`Hashable`, `Set`/`Dictionary`/`MapFromSeq`, `opaque(equatable)`/`opaque(hashable)`, pure inline collection closures, and `for-in` `\index` implemented; custom `==`/`hash(into:)` proposed in [DESIGN_CUSTOM_EQUATABLE.md](proposals/DESIGN_CUSTOM_EQUATABLE.md))  
> **Reference:** [SUBSET.md §Types](SUBSET.md#types), [SUBSET.md §Expressions and statements](SUBSET.md#expressions-and-statements), [SUBSET.md §Pure inline collection closures](SUBSET.md#pure-inline-collection-closures)  
> **Implementation:** [`tools/src/Frontend/nominals.swift`](../tools/src/Frontend/nominals.swift), [`tools/src/Frontend/types.swift`](../tools/src/Frontend/types.swift), [`tools/src/Frontend/expressions.swift`](../tools/src/Frontend/expressions.swift), [`tools/src/Frontend/expressions-stdlib.swift`](../tools/src/Frontend/expressions-stdlib.swift), [`tools/src/Frontend/statements.swift`](../tools/src/Frontend/statements.swift), [`tools/src/Core/dafny-support.swift`](../tools/src/Core/dafny-support.swift)  
> **Tests:** [`tools/test-nominals.sh`](../tools/test-nominals.sh), [`tools/test-structs.sh`](../tools/test-structs.sh), [`tools/test-contains.sh`](../tools/test-contains.sh), [`tools/test-all-satisfy.sh`](../tools/test-all-satisfy.sh), [`tools/test-verification.sh`](../tools/test-verification.sh)

---

## 1. Problem Statement: Equality vs. Structural Equality

Swift allows any `Hashable` value as a `Set` element or `Dictionary` key, and any `Equatable` value with `==`/`!=`. Dafny's native `==`, `set<T>`, and `map<K, V>` compare values by **Dafny structural equality**. Those agree only when Swift's selected `Equatable`/`Hashable` witness agrees with structural equality on the modeled representation.

That fails whenever a Swift type defines custom equality:

```swift
struct UserKey: Hashable {
  let id: Int
  let label: String

  static func == (left: UserKey, right: UserKey) -> Bool { left.id == right.id }
  func hash(into hasher: inout Hasher) { hasher.combine(id) }
}
```

Swift treats two `UserKey` values with the same `id` and different `label`s as equal keys, whereas Dafny's `map<UserKey, V>` would treat them as distinct keys. Silently lowering custom `Equatable`/`Hashable` onto Dafny's structural `==`/`set`/`map` would therefore be unsound.

**Design invariant:** Admit native Dafny `==`, `set<T>`, and `map<K, V>` **only** when LemmaSwift proves the type uses structural equality/hashing (or is a modeled built-in/audited-opaque type whose equality respects the model), and reject custom `==`/`hash(into:)` fail-closed with the exact refusal reason.

---

## 2. Implemented Structural Equality & Hashability Analysis

[`nominals.swift`](../tools/src/Frontend/nominals.swift) and [`types.swift`](../tools/src/Frontend/types.swift) implement the structural conformance gate (`NominalShape.equalityReason`, `NominalShape.hashabilityReason`, `supportsEquality`, `supportsHashability`):

### 2.1 Built-in and Audited Types

| Type | `Equatable` (`==`/`!=`) | `Hashable` (`Set`/`Dictionary` key) | Dafny model |
| --- | :---: | :---: | --- |
| `Bool`, `Int`, fixed-width ints (`UInt8`..`UInt64`, `Int32`/`Int64`, `UInt`) | Yes | Yes | Native `bool` / `int` |
| `String` (`opaque` or `asciiNoCR`) | Yes | Yes | Canonical NFC `OpaqueText` or `asciiNoCR` `string` |
| `Character` (`asciiNoCR` only) | Yes | Yes | `SwiftCharacter` |
| `Foundation.Data` | Direct `==` compares `.bytes` (ignoring `startIndex`); composite `Optional<Data>` / `Result<Data, E>` / `struct` `==` rejected | Direct `Set<Data>` / `Dictionary<Data, V>` keys normalized to `startIndex == 0`; nested `Data` in composite keys rejected | `SwiftData` |
| `Foundation.UUID` | Yes | Yes | Built-in zero-axiom `type SwiftUUID(==, !new)` |
| `String.Index` (`asciiNoCR`) | Function-local same-origin `SwiftTextIndexEq` only (blocked from generic/composite `Equatable`) | **No** | `SwiftTextIndex(source, origin, offset)` |
| `//@ extern opaque` | No | No | `type {:axiom} T(!new)` |
| `//@ extern opaque(equatable)` | Yes (`swiftc` probe verified) | No | `type {:axiom} T(==, !new)` |
| `//@ extern opaque(hashable)` | Yes (`swiftc` probe verified) | Yes (`swiftc` probe verified) | `type {:axiom} T(==, !new)` |
| `any Error` (`SwiftAnyError`) | **No** (matches Swift) | **No** (matches Swift) | `datatype SwiftAnyError = AnyError` |
| `Range<T>` / `ClosedRange<T>` | Yes | Yes (for `Hashable` bounds) | `SwiftRange<T>` / `SwiftClosedRange<T>` |
| `ArraySlice<T>` | Direct `==` compares elements | **No** (erased `startIndex`) | `.arraySlice(T)` |
| Generic `T: Equatable` / `T: Hashable` | Yes | Yes (for `T: Hashable`) | Dafny `T(==)` (see [DESIGN_SWIFT_GENERICS.md](DESIGN_SWIFT_GENERICS.md)) |
| Containers (`[T]`, `T?`, `Result<T, E>`, `Set<T>`, `[K: V]`, tuples) | Recursive on components | Recursive on components (tuples non-`Hashable` in Swift) | Native Dafny structural equality |

### 2.2 Local Structs and Enums (`nominals.swift`, `types.swift`, `sourcekit.swift`)

Structural equality/hashability admission is enforced by the whole-module **SILGen witness-table oracle** ([DESIGN_STRUCTURAL_EQUALITY_GATE.md](DESIGN_STRUCTURAL_EQUALITY_GATE.md), `SI-01`/`EN-20`):

1. **Conformance declaration:** The nominal conforms to `Equatable` / `Hashable` (directly, via a same-module extension, or automatically for payload-free / raw-value enums).
2. **SILGen witness verification (`NominalModels.verifyStructuralWitness`):** Runs `swiftc -emit-silgen -whole-module-optimization` on unmodified module sources (`WitnessTableEvidence`), verifies compiled `sil_witness_table` thunks (`Equatable.==`, `Hashable.hash(into:)`, `hashValue`, `_rawHashValue(seed:)`, and `RawRepresentable.rawValue` getter for single-field `rawValue` structs), and audits `function_ref` callees against `vettedStdlibEqualsRefs`/`vettedStdlibHashRefs`. Benign user or stdlib marker protocols are admitted while any protocol supplying custom `==` or `hash(into:)` is rejected fail-closed.
3. **No custom witness:** Neither the nominal body, nor any extension, nor module-level free functions declare a custom `==`, `!=`, `hash(into:)`, or legacy `hashValue` for the type.
4. **Recursive component check:** Every stored property or enum payload recursively supports structural equality / hashability (with cycle-safe handling for recursive datatypes).
5. **No hidden storage:** Property wrappers, `lazy` storage, and unexpanded declaration macros that alter synthesized storage are rejected.

When equality is rejected, the diagnostic surfaces `shape.equalityReason ?? shape.protocolWitnessReason` (falling back to `"No verification model for operator '=='"` when SILGen verification fails).

---

## 3. Modeled `Set<T>` and `Dictionary<K, V>` Operations

- **`Set<T>` → Dafny `SwiftSet<T>` (checked) / `set<T>` (mathematical):**
  - Literals, `Set()`, `Set(arr)`, `Set(dict.keys)`, `.count`, `.isEmpty`, `.contains(_:)`, `.union`, `.intersection`, `.subtracting`, relational predicates (`.isSubset(of:)`, `.isSuperset(of:)`, `.isStrictSubset(of:)`, `.isStrictSuperset(of:)`, `.isDisjoint(with:)` — accepting `Set<T>` or `[T]`), and mutating `.insert`, `.remove`, `.removeAll()`, `.formUnion` (accepting `Set<T>` or `[T]`, using zero-axiom `SeqToSet`). For `Set<Data>.insert`/`remove`, returned member values abstract `startIndex` nondeterministically via `.dataUnknownStartIndex`.
  - Hash values and iteration order are intentionally never modeled (Swift's `Hasher` is randomly seeded per process).
- **`Dictionary<K, V>` → Dafny `SwiftMap<K, V>` (checked) / `map<K, V>` (mathematical):**
  - `[:]`, `[K: V]()`, `Dictionary<K, V>()` (including typealiased empty initializers), dictionary literals `[k: v]`, subscript read `d[k]` (returns `Option<V>`), subscript assignment `d[k] = v` / `d[k] = optV` / `d[k] = nil`, `.updateValue(_:forKey:)`, `.removeValue(forKey:)`, `.removeAll()`, `.count`, `.isEmpty`, `.keys.contains(k)`, and `.merging(_:uniquingKeysWith:)` with an inline total 2-argument closure.
  - **Scalable literal lowering (`MapFromSeq`):** Large distinct dictionary literals (> 16 entries) lower through a zero-axiom opaque balanced builder `MapFromSeq` (`DafnySupportNeeds.mapUnion`) rather than a deeply nested `map[k1 := v1, ...]` term that can slow Z3's `map` trigger matching.
  - Under `swiftChecked`, collection mutations check `Int64` count bounds where length can grow.

---

## 4. Pure Inline Collection Closures and `for-in` `\index`

Higher-order collection operations are central to idiomatic Swift value code (`[T]`, `ArraySlice<T>`, `Foundation.Data`, `Range`/`ClosedRange`, and `asciiNoCR` `String`). See [DESIGN_COLLECTION_CLOSURES.md](DESIGN_COLLECTION_CLOSURES.md) for the full closure spec. Summary:

| Operation | Receiver(s) | Lowering |
| --- | --- | --- |
| `allSatisfy(_:)` | `[T]`, `ArraySlice<T>`, `Data`, `String` (`asciiNoCR`) | Universal Dafny quantifier `forall i \| 0 <= i < \|xs\| :: P(xs[i])` (with `SI-05` ghost safety block) |
| `contains(where:)` | `[T]`, `ArraySlice<T>`, `Data`, `String` (`asciiNoCR`) | Existential Dafny quantifier `exists i \| 0 <= i < \|xs\| :: P(xs[i])` |
| `map(_:)` | `[T]`, `ArraySlice<T>`, `String` (`asciiNoCR`) | Dafny sequence comprehension `seq(\|xs\|, i requires 0 <= i < \|xs\| => f(xs[i]))` |
| `zip(a, b).map(_:)` | `[T]`, `Foundation.Data` | Sequence comprehension up to `min(\|a\|, \|b\|)` |
| `filter(_:)` | `[T]`, `ArraySlice<T>`, `String` (`asciiNoCR`) | Transparent zero-axiom recursive helper `SeqFilter` |
| `compactMap(_:)` | `[T]`, `ArraySlice<T>`, `String` (`asciiNoCR`) | Transparent zero-axiom recursive helper `SeqCompact` (on demand) |
| `first(where:)` / `firstIndex(where:)` / `lastIndex(where:)` | `[T]`, `ArraySlice<T>` (`first`), `Data` (`firstIndex`/`lastIndex`) | Transparent zero-axiom helpers `SeqFirst`, `SeqFirstIndex`, `SeqLastIndex` |
| `Array.removeAll(where:)` | `[T]` | Lowered via negated `SeqFilter` |
| `reduce(_:_:)` / `forEach(_:)` | `[T]`, `Data`, `Range`/`ClosedRange`/`String` (`reduce`) | Desugared inline checked loop in [`statements.swift`](../tools/src/Frontend/statements.swift) |
| `Dictionary.merging(_:uniquingKeysWith:)` | `[K: V]` | Inline Dafny map comprehension with `MapKeysUnionBound` (`Core/dafny.swift`) |

### Totality & Fail-Closed Guardrails for Inline Closures

Single-expression inline closures (`{ x in ... }` or `$0`/`$1`) admit only **total, side-effect-free value expressions** over the element parameter(s) and immutable captures: field reads, comparisons, Boolean logic, arithmetic, `if`/ternary/`switch` expressions, tuple/struct/enum construction, and calls to `//@ pure` functions/methods.

The frontend rejects fail-closed:
- potentially trapping operations inside pure combinator closures (governed by `BuiltinDescriptor.closureSafety` in `Core/builtins.swift`),
- mutation, `inout`, `throws`, capture lists, multi-statement bodies (except `reduce`/`forEach`), non-`pure` calls, callback variables, and user-defined overloads.

### Sequence `for-in` Loops and `\index`

`for x in xs` (over `[T]`, `Data`, `asciiNoCR` `String`, and `.reversed()`) lowers to a Dafny `for` loop (`for tmp: int := 0 to |snapshot|`; `for ... where`, `for i in lo..<hi`/`lo...hi`/reversed ranges, and `for (a, b) in zip(...)` are also supported). Inside `//@ invariant`, `//@ assert`, `//@ assume`, and `//@ ghost` clauses of a `for` loop, `\index` refers to that zero-based iteration count so users can write prefix invariants (e.g., `//@ invariant forall(k: int, 0 <= k < \index ==> ...)`) without refactoring idiomatic `for` loops into manual index loops.

---

## 5. Deferred Work: Witnessed Equality Lane for Custom `Equatable` / `Hashable`

Supporting custom `static func ==` and `hash(into:)` (such as `UserKey` in §1) remains future work — see the proposals in [DESIGN_CUSTOM_EQUATABLE.md](proposals/DESIGN_CUSTOM_EQUATABLE.md) and [DESIGN_PROTOCOLS.md](proposals/DESIGN_PROTOCOLS.md):

1. **Witnessed equality proof:** Verify that custom `eq_K(a, b)` is reflexive, symmetric, and transitive (an equivalence relation).
2. **Hash-compatibility proof:** Model `Hasher.combine` as an ordered trace and prove `eq_K(a, b) ==> HashTrace(a) == HashTrace(b)` (or record an explicit trust boundary).
3. **Witnessed collection lane:** Represent sets/maps over custom-`Hashable` keys with extensional membership/lookup parameterized by `eq_K` rather than Dafny's native structural `set`/`map`, preserving Swift's key-replacement semantics without weakening the fast structural lane.
4. **Set/Dictionary iteration:** Sound modeling requires nondeterministic permutation choice (no order assumption), deferred as a separate design.
