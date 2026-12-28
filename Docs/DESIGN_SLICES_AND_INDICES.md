# Design: Slices, Non-Zero `startIndex`, and `String.Index` Soundness (`SI-09`, `EN-12`)

> **Status:** Design Review (Draft)  
> **Related Issues:** [`SI-09`](ISSUES.md#si-09-substring-stringindex-aliasing-on-equal-content-strings), [`EN-12`](ISSUES.md#en-12-startindex-preserving-arrayslice-and-stringutf8view-byte-slices), [`SI-02`](ISSUES.md#8-selected-resolved-soundness-issues), [`SI-25`](ISSUES.md#8-selected-resolved-soundness-issues)  
> **Related Docs:** [DESIGN_SWIFT_STRINGS.md](DESIGN_SWIFT_STRINGS.md), [DESIGN_SPAN_AND_BYTE_BUFFERS.md](proposals/DESIGN_SPAN_AND_BYTE_BUFFERS.md), [DESIGN_BUILTIN_MODELING.md](DESIGN_BUILTIN_MODELING.md)  
> **Implementation:** [`tools/src/Frontend/types.swift`](../tools/src/Frontend/types.swift), [`tools/src/Frontend/expressions.swift`](../tools/src/Frontend/expressions.swift), [`tools/src/Frontend/expressions-stdlib.swift`](../tools/src/Frontend/expressions-stdlib.swift), [`tools/src/Frontend/statements.swift`](../tools/src/Frontend/statements.swift), [`tools/src/Core/transform.swift`](../tools/src/Core/transform.swift), [`tools/src/Core/dafny.swift`](../tools/src/Core/dafny.swift), [`tools/src/Core/dafny-support.swift`](../tools/src/Core/dafny-support.swift), [`tools/src/Core/text.swift`](../tools/src/Core/text.swift)

---

## 1. Purpose

Swift collections share a distinctive, trap-prone design: **slices share their base collection's indices**.
- A `Foundation.Data` slice `d[1..<3]` has `startIndex == 1` and `endIndex == 3`; indexing `slice[0]` traps in Swift!
- An `ArraySlice<T>` `arr[1..<3]` has `startIndex == 1` and `endIndex == 3`; indexing `slice[0]` traps in Swift!
- A `Substring` `let sub = "xxabc"[idx2...]` shares its UTF-8 buffer indices with `"xxabc"` — `sub.startIndex` has internal offset `2`, whereas `String(sub).startIndex` has internal offset `0`! Using `String(sub).startIndex` on `sub` (or vice versa) traps or reads out-of-slice bytes in Swift.
- `String.UTF8View` and `Substring.UTF8View` (`s.utf8`) use the same base-shared `String.Index` space, and binary/protocol parsers (`swift-asn1`, `swift-certificates`, `swift-http-structured-headers`) rely heavily on `ArraySlice<UInt8>` and `String.UTF8View` slices.

Currently LemmaSwift treats these four slice families **inconsistently**:
1. `Foundation.Data` has a mature `(bytes, startIndex)` model (`SwiftData`).
2. `ArraySlice<T>` erases `startIndex` (blocking indexing, slicing, `startIndex`, `endIndex`, `popFirst()`, `firstIndex(where:)`).
3. `String` / `Substring` collapse both into one zero-origin `SwiftText` type and model `String.Index` by string *value* (`SwiftTextIndex(source: SwiftText, offset: int)`), causing **`SI-09`**.
4. `String.UTF8View` has zero support yet.

This document audits all four families and evaluates coherent design alternatives to close `SI-09` and implement `EN-12`.

---

## 2. Current Implementation Audit

### 2.1 `Foundation.Data` (`SwiftData`) — Mature, with Minor Gaps
- **Representation (`dafny-support.swift:555-557`):** `datatype SwiftData = MakeSwiftData(bytes: seq<SwiftUInt8>, startIndex: int)`.
- **`startIndex` semantics:**
  - *Resets to `0`*: `Data()`, `Data(count:)`, `Data(capacity:)`, `Data(bytes)` (including `Data(existingData)`), `[UInt8] + Data`.
  - *Preserves `d.startIndex`*: `d[..<hi]`, `d + other`, `d.append(...)`, `d.insert(byte, at:)` (`SI-25`), `d.prefix(n)`.
  - *Shifts `startIndex`*: `d[lo..<hi]`, `d[lo...hi]`, `d[lo...]`, `d.removeFirst()`, `d.removeFirst(n)`, `d.dropFirst([n])`.
  - *Ignores `startIndex`*: `d == rhs` (`a.bytes == b.bytes`), `d.starts(with:)`.
  - *Normalizes keys to `startIndex = 0`*: direct `Set<Data>` and `Dictionary<Data, V>` (`dafny.swift:700-764`, `transform.swift:172-185`); `Data` is blocked from composite `Equatable`/`Hashable` synthesis and generic `T: Equatable`/`Hashable` (`types.swift:682, 701`, `SI-02`).
- **Remaining minor gaps on `SwiftData`:**
  1. **Validity gap in `mathematical` mode (`dafny.swift:75-82`):** Under `swiftChecked`, `.data` enforces `0 <= v.startIndex && v.startIndex + |v.bytes| <= Int64Max`. Under `mathematical`, `validity` returns `nil` for `.data`, so `0 <= v.startIndex` is NOT enforced on `Data` parameters/returns, and nested `Set<Data>` / `Dictionary<Data, V>` inside tuples/optionals/structs only propagates `startIndex == 0` under `swiftChecked`.
  2. **Missing ops:** `d[i] = byte`, `d += other`, `d[...]`, `d.popFirst()`, `d.indices`, `d.distance(from:to:)`, `d.index(_:offsetBy:)`, `d.index(after:)`.

### 2.2 `ArraySlice<T>` (`.arraySlice`) — Erases `startIndex` (`EN-12`)
- **Current representation (`dafny.swift:69, 770`):** `.arraySlice(T)` maps directly to `SwiftArray<T>` (`seq<T>`), and `.arrayFromSlice` is identity. `startIndex` is erased!
- **Works today:** creation via `arr[lo..<hi]` / `arr[lo...hi]` / `arr[lo...]` / `arr[..<hi]` / `arr[...]` / `dropFirst` / `prefix` / `suffix`; `Array(slice)`; `Data(slice)`; `count`, `isEmpty`, `first`, `last`; `+`; `map`/`compactMap`/`filter`/`allSatisfy`/`contains(where:)`/`first(where:)`; `==` (matches Swift's element-only equality).
- **Fail-closed rejections due to erased `startIndex`:** `slice[i]`, `slice[lo..<hi]`, `slice.startIndex`, `slice.endIndex`, `slice.indices`, `slice.index(after:)`, `slice.index(_:offsetBy:)`, `slice.distance(from:to:)`, `slice.firstIndex(where:)`, `slice.lastIndex(where:)`, `slice.firstIndex(of:)`, `slice.popFirst()`, `slice.removeFirst()`, `slice.prefix(while:)`, `for x in slice`, `slice.reduce`, `slice.forEach`.

### 2.3 `String.Index` & `Substring` (`SwiftTextIndex`) — Soundness Bug `SI-09`
- **Current representation (`types.swift:116, 134-141, 211`; `dafny-support.swift:486-488`):**
  - Both `String` and `Substring` collapse to `.text` (`SwiftText`).
  - Both `String.Index` and `Substring.Index` map to `.textIndex` (`datatype SwiftTextIndex = SwiftTextIndex(source: SwiftText, offset: int)`).
  - `s.startIndex` → `SwiftTextIndex(s, 0)`; `s.endIndex` → `SwiftTextIndex(s, |s|)`; `s[lo...]` → `s[lo.offset..]`.
  - Every index operation (`index(_:offsetBy:)`, `s[idx]`, `s[a..<b]`, `s[..<hi]`, `s[lo...]`) checks `idx.source == s` (`transform.swift:533-546`).
- **Why `SI-09` is unsound (two concrete failure modes):**
  1. **Cross-string / `Substring`-vs-`String` aliasing:**
     ```swift
     let full = "xxabc"
     let idx2 = full.index(full.startIndex, offsetBy: 2)
     let sub: Substring = full[idx2...]   // Swift: sub.startIndex has UTF-8 offset 2!
     let copy: String = String(sub)       // Swift: copy.startIndex has UTF-8 offset 0!
     let ch = sub[copy.startIndex]        // Swift: TRAPS / reads wrong byte!
     ```
     In LemmaSwift today, `sub` and `copy` are both `"abc"`, so `copy.startIndex` and `sub.startIndex` both equal `SwiftTextIndex("abc", 0)` — Dafny proves `sub[copy.startIndex] == "a"` and `sub.startIndex == copy.startIndex`!
  2. **Stale index across `var` reassignment to an equal-content string:**
     ```swift
     var s = "abc"
     let i = s.startIndex
     s = "xxabc"[...] // or mutated/reallocated with different UTF-8 / base buffer
     ```
     Because `SwiftTextIndex` checks only `i.source == s` (character content equality), reassigning or slicing into an equal-content `Substring` preserves index validity in Dafny when Swift invalidates it!
  3. **False rejection of valid Swift base-to-substring indexing:**
     Conversely, `let i = full.index(full.startIndex, offsetBy: 3); let sub = full[idx2...]; sub[i]` is 100% valid Swift (both share `full`'s indices), yet LemmaSwift rejects it because `i.source == "xxabc" != "abc"`.

### 2.4 `String.UTF8View` — Unmodeled Today
- Zero support in `types.swift`, `expressions.swift`, `expressions-stdlib.swift`, or `text.swift`.
- Needed by `swift-asn1`, `swift-certificates` (`IPConstraints`, `DNSNames`, `ServerIdentityPolicy`), and `swift-http-structured-headers` (`s.utf8`, `ArraySlice(s.utf8)`, `for b in s.utf8`, `popFirst()`, `prefix(while:)`, byte slicing).

---

## 3. Design Alternatives

### 3.1 Fixing `SI-09` (`String.Index` & `Substring`)

#### Alternative S1: Separate `.substring` Type + Base-Offset / Token Identity (Most Faithful)
Model `Substring` as its own IR type `.substring` (distinct from `.text` / `String`):
```dafny
datatype SwiftString = MakeSwiftString(chars: SwiftText, id: int)  // or fresh ghost token per allocation/mutation
datatype SwiftSubstring = MakeSwiftSubstring(base: SwiftText, baseId: int, lo: int, hi: int)
datatype SwiftTextIndex = SwiftTextIndex(baseId: int, offset: int)
```
- Every `String` literal/parameter/mutation gets a fresh `id` (or tracks a ghost `version: int` incremented on every reassignment/mutation of a `var s: String`).
- `sub = full[a..<b]` inherits `baseId = full.id`, `lo = a.offset`, `hi = b.offset`.
- `String(sub)` creates a **fresh** `baseId` with `chars = sub.base[sub.lo..sub.hi]` (offset `0`).
- `sub.startIndex` is `SwiftTextIndex(sub.baseId, sub.lo)` and `sub.endIndex` is `SwiftTextIndex(sub.baseId, sub.hi)`!
- Validating `sub[idx]` checks `idx.baseId == sub.baseId && sub.lo <= idx.offset < sub.hi`.

- **Pros:**
  - Models Swift's exact `Substring` index-sharing semantics!
  - Fixes **both** soundness bugs (`sub[String(sub).startIndex]` fails `baseId` check; `var` mutation invalidates old indices) **and** the false rejection (`sub[fullIdx]` now verifies!).
- **Cons:**
  - Requires threading a ghost `id` into `String` (meaning `String ==` must ignore `id`, just like `Data ==` ignores `startIndex`, which breaks direct Dafny `==` on `SwiftText` unless `Set<String>`/`Dictionary<String, V>` normalize `id` to `0` — a major churn to every existing string proof!).

#### Alternative S2: Separate `.substring` with `(chars, startOffset)` + Disallow Cross-`Substring`/`String` Index Sharing (Middle Ground, Recommended!)
Keep `String` as plain `SwiftText` (zero churn to `Set<String>`, `Dictionary<String, V>`, `s1 == s2`, and all existing string proofs!), and introduce a **distinct** `SwiftSubstring` model + **per-variable provenance tagging** on `SwiftTextIndex`:
1. **Separate `.substring` (`SwiftSubstring(chars: SwiftText, startOffset: int, origin: int)`):**
   - `sub = s[a..<b]` produces `MakeSwiftSubstring(s[a.offset..b.offset], a.offset, origin)` with `origin` distinct from `0` (or per-slice monotonic ghost token in `DafnyLowering`).
   - `String(sub)` projects `sub.chars` (`SwiftText`, origin `0`).
   - `sub.startIndex` has `(origin: sub.origin, offset: sub.startOffset)`.
   - `s.startIndex` on a `String` `s` has `(origin: varOrigin(s), offset: 0)` where each `String` parameter / `let` / `var` assignment in `DafnyLowering` gets a distinct ghost `origin` (an integer constant `1`, `2`, ... per binding/reassignment — NOT stored inside `SwiftText`!).
2. **Checking `s[idx]` / `sub[idx]`:**
   - Checks `idx.origin == currentOrigin(s)` AND `startOffset <= idx.offset < endOffset`!
   - If `var s` is reassigned (`s = ...` or `s.append(...)`), `currentOrigin(s)` bumps to a fresh constant, immediately invalidating any previously obtained `String.Index`!
   - Because `origin` lives ONLY in `DafnyLowering`'s local-variable metadata + `SwiftTextIndex` (never inside `SwiftText`!), `String` stays plain `seq<char>` with zero impact on `String ==`, `Set<String>`, or `Dictionary<String, V>`!
   - If a `String.Index` is passed across a function boundary (parameter/return), its `origin` is unknown (unless paired with its owning string via a spec or rejected across unlinked strings), preventing cross-string aliasing!

- **Pros:**
  - Zero disruption to `SwiftText` (`seq<char>`), `Set<String>`, `Dictionary<String, V>`, or any existing string proofs!
  - Completely closes **both** `SI-09` holes: `sub[String(sub).startIndex]` fails (`origin` and `startOffset` mismatch!), equal-content `s1[s2.startIndex]` fails (`origin(s1) != origin(s2)`!), and mutating `var s` invalidates stale indices!
  - Also supports valid base-to-substring indexing if `sub` inherits `base`'s `origin` and `startOffset = a.offset`!
- **Cons:**
  - Slightly more bookkeeping in `DafnyLowering` to track `stringOrigin[varID]` (analogous to `localTypes` across branches/loops; if a `var s` is reassigned inside one branch of an `if` or inside a `while` loop, merge to a fresh symbolic `origin` so pre-branch indices cannot be assumed valid post-mutation).

#### Alternative S3: Restrict `String.Index` Out of `Substring` (Minimal Tactical Fix)
Keep `SwiftTextIndex(source, offset)` for `String` only, and reject creating or using `String.Index` on `Substring` (forcing callers to convert `String(sub)` before indexing, and rejecting `String.Index` across `var` mutations).
- **Pros:** Very small diff (~30 LOC).
- **Cons:** Still fails on equal-content distinct `String` variables (`let s1 = "abc"; let s2 = "abc"; s1[s2.startIndex]` — though in Swift with ASCII literals those happen to share offset 0, on non-ASCII or mutated strings it's conceptually unsound), and blocks idiomatic `Substring` parsing.

---

### 3.2 Implementing `EN-12` (`ArraySlice<T>` and `String.UTF8View`)

#### `ArraySlice<T>`: Mirror `SwiftData` with `SwiftArraySlice<T>`
Replace `.arraySlice(T)`'s Dafny erasure (`seq<T>`) with a dedicated, on-demand generic datatype mirroring `SwiftData`:

```dafny
datatype SwiftArraySlice<T> = MakeSwiftArraySlice(elements: seq<T>, startIndex: int)
```

With the exact same discipline learned from `SwiftData` (`SI-02`, `SI-25`):
- **Validity invariant** (in **both** `swiftChecked` and `mathematical`!): `0 <= v.startIndex` (and in `swiftChecked`, `|v.elements| <= Int64Max && v.startIndex + |v.elements| <= Int64Max`), plus element validity.
- **Slicing & mutation operations:**
  - `arr[lo..<hi]` → `MakeSwiftArraySlice(arr[lo..hi], lo)`; `arr[lo...]` → `MakeSwiftArraySlice(arr[lo..], lo)`; `arr[..<hi]` → `MakeSwiftArraySlice(arr[..hi], 0)`; `arr[...]` → `MakeSwiftArraySlice(arr, 0)`.
  - `slice[i]` → `slice.elements[i - slice.startIndex]` with `assert slice.startIndex <= i < slice.startIndex + |slice.elements|`.
  - `slice[lo..<hi]` → `MakeSwiftArraySlice(slice.elements[lo - slice.startIndex .. hi - slice.startIndex], lo)` with `assert slice.startIndex <= lo <= hi <= slice.startIndex + |slice.elements|`.
  - `slice.startIndex` → `slice.startIndex`; `slice.endIndex` → `slice.startIndex + |slice.elements|`; `slice.count` → `|slice.elements|`.
  - `slice.popFirst()`: if `|elements| == 0`, returns `None` (unchanged); else updates `slice` to `MakeSwiftArraySlice(elements[1..], startIndex + 1)` and returns `Some(elements[0])`.
  - `slice.dropFirst(n)` / `slice.removeFirst(n)` / `slice.prefix(n)` / `slice.prefix(while:)` / `slice.firstIndex(where:)` / `slice.lastIndex(where:)` (shifting optional index by `+ slice.startIndex`, just like `SwiftData`!).
  - `Array(slice)` → `slice.elements` (zero-origin `seq<T>`).
- **`Equatable` / `Hashable` gate (mirroring `SI-02` on `Data`):**
  - `slice1 == slice2` lowers to `slice1.elements == slice2.elements` (ignoring `startIndex`).
  - `supportsEquality(.arraySlice)` / `supportsHashability(.arraySlice)` return `false` for generic/composite structural synthesis (preventing Dafny record equality from comparing `startIndex`), while direct `Set<ArraySlice<T>>` / `Dictionary<ArraySlice<T>, V>` normalize `startIndex` to `0` if needed.

#### `String.UTF8View`: Two Clean Options
- **Option U1 (ASCII-only `asciiNoCR` bridge — Recommended First Step):**
  - Under `textProfile == "asciiNoCR"`, every character in `SwiftText` is a single 7-bit ASCII byte (`0 <= c as int < 128 && c as int != 13`)!
  - Therefore `s.utf8` has an **exact, constructive, axiom-free bijection** with `seq(|s|, i => (s[i] as int) as SwiftUInt8)`!
  - `Array(s.utf8)` and `ArraySlice(s.utf8)` lower immediately to `seq<SwiftUInt8>` / `MakeSwiftArraySlice(..., 0)`.
  - `for b in s.utf8`, `s.utf8.count`, `s.utf8.isEmpty`, `s.utf8.first`, `s.utf8.allSatisfy`, `s.utf8.contains(where:)` all work immediately with **zero** UTF-8 encoding complexity!
  - Under `textProfile == "opaque"`, `.utf8` fails closed cleanly.
- **Option U2 (General UTF-8 Scalar Encoding):**
  - Define constructive `UTF8EncodeScalar(c: char): seq<SwiftUInt8>` and `Flatten` over arbitrary Unicode scalars.
  - Only needed once non-ASCII Unicode profiles exist; unnecessary under `asciiNoCR` where every scalar is 1 byte.

---

## 4. Cleanup Also Needed on Existing `SwiftData`

Regardless of which `SI-09` alternative is chosen:
1. Enforce `0 <= v.startIndex` in `validity` for `.data` (and `.arraySlice`) in **both** `mathematical` and `swiftChecked` modes (`dafny.swift:75-82`), and recurse `Set<Data>`/`Dictionary<Data, V>` `startIndex == 0` validity through tuples/optionals/structs in `mathematical` mode too.
2. Add `d[i] = byte`, `d += other`, `d[...]`, and `d.popFirst()` for parity with `SwiftArraySlice<UInt8>`.

---

## 5. Open Questions

1. For `SI-09`, does **Alternative S2** (keep `SwiftText` as plain `seq<char>` + separate `SwiftSubstring(chars, startOffset, origin)` + per-binding ghost `origin` in `DafnyLowering`) hit the right balance between full soundness and zero churn on existing string proofs?
2. For `ArraySlice<T>` (`EN-12`), switching `.arraySlice` from `seq<T>` to `MakeSwiftArraySlice(elements, startIndex)` will update `.dfy.gen` on existing `ArraySlice` tests/case studies (where `Array(slice)` will project `.elements`). Is a one-time refresh acceptable in exchange for unlocking `slice[i]`, `popFirst()`, `startIndex`/`endIndex`, and `swift-asn1` / `swift-certificates` byte parsers?
3. For `String.UTF8View`, should we start with **Option U1** (`asciiNoCR` exact 1-byte projection + `Array(s.utf8)` / `ArraySlice(s.utf8)` / `for b in s.utf8`) and keep `String.UTF8View.Index` sharing gated behind `SI-09`?
