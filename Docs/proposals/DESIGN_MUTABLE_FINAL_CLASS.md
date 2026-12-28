# [Proposal] Design: Verifying Mutable `final class` Types in LemmaSwift

> [!NOTE]
> ***Proposal* — Intentionally Not Yet Implemented:** This document is a forward-looking design proposal for a capability that is **not yet implemented** in `tools/` on purpose. It is staged here for design review before any implementation begins; see [SUBSET.md](../SUBSET.md) for what `lemmaswift` accepts today.

> **Status:** *Proposal* (intentionally not yet implemented — requires review before implementation)  
> **Motivating Case Studies:** `duckduckgo-apple-browsers` (`WireGuardPeer.ReplayWindow` RFC 6479 8128-packet sliding-window anti-replay bitmap; `SegmentSkipPrefixList.PrefixList`), `Signal-iOS` (`SignalServiceAddress` / stateful coordinators), `KeePassium` & `Bitwarden` vault managers  
> **Related Docs:** [DESIGN_VALUE_SEMANTICS.md](../DESIGN_VALUE_SEMANTICS.md), [DESIGN_BROWNFIELD_IOS.md](../DESIGN_BROWNFIELD_IOS.md), [SUBSET.md](../SUBSET.md)

---

## 1. Problem & Motivation

LemmaSwift currently verifies pure value types (`struct`, `enum`) and **stateless** `class` owners (fieldless `final class` / `private` methods, or `//@ assume_final` on fieldless non-final classes — [DESIGN_BROWNFIELD_IOS.md §7](../DESIGN_BROWNFIELD_IOS.md)).

In real brownfield iOS/macOS codebases, however, high-value stateful security kernels are frequently written as **`final class`es whose stored properties are purely value-typed** (arrays, integers, structs, enums) — chosen as `class` solely for in-place reference sharing across a single owning coordinator (e.g., an actor, serial queue, or parent peer object) rather than inheritance or complex aliasing graphs.

### Concrete Example: `WireGuardPeer.ReplayWindow` (`duckduckgo-apple-browsers`)

```swift
final class ReplayWindow {
    private static let blockBitLog = 6
    private static let blockBits = 1 << blockBitLog         // 64
    private static let ringBlocks = 1 << 7                  // 128
    private static let windowSize = UInt64((ringBlocks - 1) * blockBits) // 8128
    private static let blockMask = UInt64(ringBlocks - 1)   // 127
    private static let bitMask = UInt64(blockBits - 1)      // 63

    private var highest: UInt64 = 0
    private var words = [UInt64](repeating: 0, count: ReplayWindow.ringBlocks)

    func accept(_ counter: UInt64) -> Bool {
        let block = counter >> Self.blockBitLog
        if counter > highest {
            clearAdvancingBlocks(after: highest >> Self.blockBitLog, through: block)
            highest = counter
        } else if highest - counter > Self.windowSize {
            return false
        }
        let word = Int(block & Self.blockMask)
        let bit = UInt64(1) << (counter & Self.bitMask)
        guard words[word] & bit == 0 else { return false }
        words[word] |= bit
        return true
    }

    private func clearAdvancingBlocks(after previous: UInt64, through current: UInt64) {
        let distance = min(current - previous, UInt64(Self.ringBlocks))
        guard distance > 0 else { return }
        for offset in 1...distance { words[Int((previous + offset) & Self.blockMask)] = 0 }
    }
}
```

**Verification payoff if supported:**
1. **Zero out-of-bounds traps**: `words.count == 128`, `0 <= word < 128`, `0 <= (counter & 63) < 64`, `0 <= Int((previous + offset) & 127) < 128` across every sequence of `accept(_:)` calls, including `UInt64.max` boundary jumps (`previous + offset` overflow check!).
2. **RFC 6479 anti-replay soundness**: Once `accept(c)` returns `true`, any subsequent `accept(c)` returns `false`; any `c` with `highest - c > 8128` is rejected without mutating `words` or `highest`.
3. **Real edge-case check**: On line 509, `previous + offset` can be verified against `UInt64` overflow when `current` is near `UInt64.max` (`current >> 6 <= (UInt64.max >> 6)`, so `previous + offset <= current <= 2^58 - 1`, provably overflow-free!).

---

## 2. Why Naive Value Lowering Is Unsound for Arbitrary Classes

Lowering a `class` directly to a Dafny `datatype` (like a `struct`) is **unsound in general** because:
1. **Aliasing**: Two variables `a` and `b` of type `ReplayWindow` may point to the same heap instance; mutating `a.accept(5)` mutates `b`'s state simultaneously.
2. **Escape & re-entrancy**: If a method passes `self` to a callback, stores `self` in a global/collection, or calls an unverified method that aliases `self`, hidden mutations can violate local reasoning.
3. **Identity equality**: `a === b` observes object identity, which value types lack.
4. **Inheritance / dynamic dispatch**: Non-`final` classes allow subclass overrides that violate base contracts or add unmodeled stored fields.
5. **Concurrency**: Two threads calling `accept(_:)` concurrently without synchronization race on `highest` and `words`.

Any sound design must either **restrict the subset** to exclude aliasing/inheritance (Option A) or **model heap references and framing** in Dafny (Option B).

---

## 3. Design Options Compared

### Option A: Isolated Single-Owner `final class` (Value-State Projection)

Model a restricted `final class` as a Dafny `datatype` (identical to a `struct` whose methods are implicitly `mutating`), subject to strict compiler-checked non-aliasing rules:

1. **Class declaration restrictions**:
   - Must be `final class` with no superclass (`superclass == nil`), no `deinit`, no `weak`/`unowned` properties, no `didSet`/`willSet`, and no generic reference fields.
   - Every stored property must have a modeled **value type** (`Int`, `UInt64`, `[UInt64]`, `Data`, `struct`, `enum`, etc. — no class-typed stored fields).
   - No `===` / `!==` or `ObjectIdentifier` operations in verified bodies.
2. **Method signature & body restrictions (No-Escape / No-Alias)**:
   - Only `self` may have the mutable class type: no parameter, local variable, struct/enum field, collection element, or return value in a verified method may have a mutable `final class` type (except `init` returning `Self`).
   - `self` cannot be captured by closures, passed to any other function/method, or assigned to a local variable (`let other = self` is forbidden).
   - Within a method of `C`, calls to other verified methods on `self` (e.g., `clearAdvancingBlocks(...)`) lower identically to `mutating` struct calls (`self := C_clearAdvancingBlocks(self, ...)`).
   - No `async`/`await` or `actor` isolation; sequential exclusive access from the caller is an explicit trust boundary.
3. **Class-level representation invariants**:
   - Support `//@ invariant <pred>` on the `final class` declaration (e.g., `//@ invariant words.count == 128`), automatically conjoined to `ensures` of every verified `init` and both `requires` and `ensures` of every verified instance method.
4. **Auditability**:
   - Because external unverified callers could theoretically hold concurrent references to the `final class` instance (not prevented by Swift's type system unless the class is `private` or `~Copyable`), emit either:
     - **0 axioms** if the class is `private`/`fileprivate` and LemmaSwift verifies no alias escapes inside the file; OR
     - An explicit audited assumption marker (e.g., `//@ assume_isolated` emitting a `lemma {:axiom} <Class>_assume_isolated()` visible to `dafny audit`, mirroring `//@ assume_final`).

### Option B: Native Dafny `class` with Dynamic Frames (`modifies this`)

Lower `final class C` directly to a Dafny `class C` whose fields are mutable `var`s on Dafny's heap:
- Every instance method gets `modifies this`, `requires Valid()`, `ensures Valid()`, and uses Dafny's native `old(this.field)`.
- Allows multiple `C` references in scope (including `a == b` reference aliasing checks `a != b`), as long as every stored field is a value type (so the footprint `Repr` is trivially `{this}` — no nested heap objects!).
- **Cost**:
  - Introduces Dafny heap reasoning (`fresh`, `allocated`, `modifies`, `reads this`) into `ir.swift`, `transform.swift`, and `dafny.swift`.
  - Pure `//@ pure` functions on `C` require `reads this` clauses and cannot be freely mixed with value-type datatypes without heap threading.
  - Still requires non-concurrency (single-threaded / actor-serialized access) as a trust boundary because Dafny's heap model is sequential.

### Comparison & Recommendation

| Criterion | Option A (Value-State Projection) | Option B (Dafny `class` + `modifies this`) |
|---|---|---|
| Handles `ReplayWindow`, `PrefixList`, stateful decoders | Yes | Yes |
| Supports two `C` instances in same method (`c1.merge(c2)`) | No (rejected fail-closed) | Yes (with `requires c1 != c2`) |
| Reuses existing `struct` mutating-method lowering & `\old(...)` | ~95% reuse | Requires new heap-aware IR & Dafny emitter |
| Z3 / Dafny solver overhead | Minimal (pure value frames) | Higher (heap frame axioms on every method) |
| Soundness & auditability | Sound under single-owner non-alias check + explicit `//@ assume_isolated` | Sound under sequential heap + explicit `reads`/`modifies` |

**Recommendation:** Implement **Option A first** (Phase 1), reserving **Option B** only if a real case study requires multi-instance aliasing methods (`a.transfer(to: b)`). Option A keeps LemmaSwift's entire Dafny backend heap-free, preserves fast Z3 verification times, and covers `WireGuardPeer.ReplayWindow` and `SegmentSkipPrefixList.PrefixList` with minimal surface area.

---

## 4. Detailed Specification (Option A)

### 4.1 Eligibility Gate (`nominals.swift`)
A `ClassDeclSyntax` is eligible as a **stateful value-projected class** iff:
1. Declared `final` (no subclassing; `//@ assume_final` is NOT accepted for stateful classes because subclasses could add stored fields).
2. Inherits no superclass (protocol conformances like `Sendable` or `Equatable` are checked under existing nominal boundary rules; custom `==` remains rejected).
3. Has no `deinit`, no `weak`/`unowned`/`lazy` stored properties, no property observers (`willSet`/`didSet`), and no generic parameters (Phase 1).
4. All stored properties resolve to modeled value types (no class-typed fields, no recursive references).
5. Opted in explicitly via `//@ verify_class` or `//@ assume_isolated` on the class declaration (so existing fail-closed rejection of ordinary classes is preserved without surprises).

### 4.2 Class Invariants & Initializers
- `//@ invariant <expr>` attached to the `final class` body/declaration is typechecked by `spec.swift` inside an instance helper method on `C`.
- Every verified `init` of `C` automatically receives `ensures <class invariants>`.
- Default stored property initializers (e.g., `private var highest: UInt64 = 0`, `private var words = [UInt64](repeating: 0, count: ReplayWindow.ringBlocks)`) are evaluated in declaration order at the start of synthesized or explicit `init()` (reusing `initFieldLocals` in `resolve.swift`).
- Every verified instance method of `C` automatically receives `requires <class invariants>` and `ensures <class invariants>` (unless `private` and explicitly opting out, though keeping invariants on all methods by default is cleaner).

### 4.3 No-Alias / No-Escape Static Checker
Inside any verified method/initializer of `C` (and across the module):
- `C` may appear ONLY as the implicit `self` receiver of methods/properties/initializers of `C` (and the return type of `C.init`).
- Any parameter, local variable, field, array/set/dict element, optional, tuple, or return value of type `C` in a verified signature or body is rejected with a clear diagnostic:
  `Mutable final class 'ReplayWindow' cannot be passed, returned, or aliased as a value; only 'self' mutations are supported`.
- Reading `self` as a standalone value expression (not as receiver of `.field` or `.method(...)`) is rejected.
- All verified instance methods on `C` are treated identically to `mutating` struct methods in `ir.swift` (`self_in -> self_out`), enabling `\old(self.highest)` and `\old(self.words)` in `//@ ensures` and loop invariants.

### 4.4 Audit Boundary
- Emit `lemma {:axiom} <Class>_assume_isolated()` in `__LemmaSwiftSupport.dfy` (1 `dafny audit` finding per verified stateful `final class`), documenting the sequential non-aliased ownership assumption for external Swift callers.
- If the class is `private` or `fileprivate` AND an optional escape pass proves no reference to the class escapes the file, a future Phase 2 could eliminate the axiom; Phase 1 always emits the explicit audit marker so nothing is ever hidden.

---

## 5. Verification Plan & Test Matrix

### Positive Tests (`tools/fixtures/mutable-final-class.swift`)
1. **Minimal `ReplayWindow` clone**: `final class ReplayWindow` with `highest: UInt64`, `words: [UInt64]`, class invariant `words.count == 128`, `accept(_:)` and private `clearAdvancingBlocks(after:through:)` verifying bounds safety and duplicate rejection.
2. **Method calling helper method on `self`**: verifies state mutation threads through `self := helper(self, ...)` and preserves `\old(...)` in `ensures`.
3. **Class invariant enforcement**: verifies `init()` establishes invariant and methods preserve it.

### Negative Tests (`tools/test-mutable-final-class.sh`)
1. Non-`final` stateful class rejected fail-closed (even with `//@ assume_final`).
2. Stateful class with a class-typed stored field rejected fail-closed.
3. Passing `self` to a function or storing `let alias = self` rejected fail-closed.
4. Taking a mutable `final class` as a parameter `func merge(_ other: ReplayWindow)` rejected fail-closed.
5. Method that violates the class invariant (`words.removeLast()`) rejected by Dafny.
6. `dafny audit` confirms exactly 1 finding (`<Class>_assume_isolated`) for an opted-in stateful `final class`.
