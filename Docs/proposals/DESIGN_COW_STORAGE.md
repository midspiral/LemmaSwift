# [Proposal] Design: Verifying Copy-on-Write (`_Storage` + `isKnownUniquelyReferenced`) Structs in LemmaSwift

> [!NOTE]
> ***Proposal* — Intentionally Not Yet Implemented:** This document is a forward-looking design proposal for a capability that is **not yet implemented** in `tools/` on purpose. It is staged here for design review before any implementation begins; see [SUBSET.md](../SUBSET.md) for what `lemmaswift` accepts today.

> **Status:** *Proposal* (intentionally not yet implemented — requires review before implementation)  
> **Motivating Case Studies:** `swift-http-types` (`HTTPRequest.PseudoHeaderFields`, `HTTPResponse.PseudoHeaderFields`), `swift-collections`, `swift-nio`, `swift-certificates`  
> **Related Docs:** [DESIGN_VALUE_SEMANTICS.md](../DESIGN_VALUE_SEMANTICS.md), [DESIGN_MUTABLE_FINAL_CLASS.md](DESIGN_MUTABLE_FINAL_CLASS.md), [DESIGN_CUSTOM_EQUATABLE.md](DESIGN_CUSTOM_EQUATABLE.md)

---

## 1. Problem & Motivation

High-performance Swift value types routinely avoid copying large structs by boxing their stored fields in a `private final class _Storage` and restoring value semantics via `isKnownUniquelyReferenced(&self._storage)` before every mutation.

In Apple's `swift-http-types`, both `HTTPRequest.PseudoHeaderFields` (`HTTPRequest.swift:153-295`) and `HTTPResponse.PseudoHeaderFields` (`HTTPResponse.swift:176-244`) use this exact idiom:

```swift
public struct PseudoHeaderFields: Sendable, Hashable {
    private final class _Storage: @unchecked Sendable, Hashable {
        var status: HTTPField
        var reasonPhrase: String

        init(status: HTTPField, reasonPhrase: String) {
            self.status = status
            self.reasonPhrase = reasonPhrase
        }

        func copy() -> Self {
            .init(status: self.status, reasonPhrase: self.reasonPhrase)
        }
        ...
    }

    private var _storage: _Storage

    public var status: HTTPField {
        get { self._storage.status }
        set {
            precondition(newValue.name == .status, "Cannot change pseudo-header field name")
            precondition(Status.isValidStatus(newValue.value), "Invalid status code")

            if !isKnownUniquelyReferenced(&self._storage) {
                self._storage = self._storage.copy()
            }
            self._storage.status = newValue
        }
    }
}
```

Currently, LemmaSwift rejects `HTTPRequest`, `HTTPResponse`, `HTTPRequest.PseudoHeaderFields`, and `HTTPResponse.PseudoHeaderFields` because:
1. `_Storage` is a `class` with mutable stored properties (rejected by `nominals.swift`).
2. `isKnownUniquelyReferenced(&self._storage)` uses `inout` (`&`) and a runtime reference-count query not modeled in Dafny.

**Verification payoff if supported:**
- Unlocks `HTTPRequest`, `HTTPResponse`, and `HTTPParsedFields.{request, response}` (`HTTPParsedFields.swift:128-171`), including proving `Int(statusString)!` never traps after `HTTPResponse.Status.isValidStatus(statusString)` and proving pseudo-header setters uphold `:method`/`:status` name invariants without aliasing leaks!
- Acts as a **compile-time CoW soundness checker**: if any mutating method or setter forgets `isKnownUniquelyReferenced` before mutating `self._storage`, verification rejects it immediately.

---

## 2. Key Insight: Sound Value-Semantic Erasure of Verified CoW Boxes

A CoW wrapper `struct W` does **not** require a general heap or separation-logic model in Dafny! If `W` satisfies a strict, mechanically checkable **CoW Encapsulation Discipline**, then `W` is **observationally indistinguishable** from a flat value-typed `struct` containing `_Storage`'s stored fields directly:

```dafny
// Swift struct PseudoHeaderFields { private var _storage: _Storage }
// lowers directly to a pure value datatype:
datatype PseudoHeaderFields = MakePseudoHeaderFields(status: HTTPField, reasonPhrase: SwiftText)
```

Because `isKnownUniquelyReferenced(&self._storage)` guarantees exclusive ownership before any write to `self._storage`, mutating `self._storage.status = newValue` cannot affect any other copy of `W` in the program — which is **literally** Dafny's pure functional record update `self.(status := newValue)`.

---

## 3. Mechanically Checked CoW Encapsulation Discipline

A `struct W` qualifies for CoW value lowering (opt-in via `//@ cow_box` on `W` or `_Storage`, or automatic detection for `private final class` single-field boxes) **if and only if ALL six conditions hold**:

### Condition 1: Closed Storage Type
- The boxed storage type `S` is a `private final class` declared inside `W` (no external subclassing, no external references).
- Every stored property of `S` has a **value type** already supported by LemmaSwift (no nested unverified classes, closures, or unsafe pointers).
- `S` has no `deinit` with observable side effects.

### Condition 2: Single Unescaped Private Reference
- `W` has a `private var _storage: S` stored property (additional value-typed stored properties on `W` are allowed alongside `_storage`).
- Across **all** declarations and extensions of `W` in the file (the entire visibility boundary of `private`), `self._storage` is **never**:
  - returned from any function/getter,
  - passed to any function other than `Swift.isKnownUniquelyReferenced(&self._storage)` or a verified `S` method,
  - assigned to a global, static, or non-`self._storage` variable, or
  - captured by an escaping closure.
- Exception: copying `let other = self` copies the struct value (aliasing `_storage` transiently), which is precisely what Condition 4 guards.

### Condition 3: Verified Identity-Preserving `copy()`
- `S` defines a `copy()` method (or cloning `init`) that allocates a fresh `S` instance and copies every stored field unmodified:
  - Syntactically checked to construct a fresh `S(...)` (never returning `self`!).
  - Verified in Dafny to preserve all field values (`Copy_S(s) == s`).

### Condition 4: Copy-Before-Write Dominance on Every Mutation
- Inside every `mutating func` and property `set` on `W` (excluding `init`, where `self._storage` is freshly constructed and guaranteed uniquely referenced):
  - Every write to `self._storage.<field>` (or call to a mutating method on `self._storage`) MUST be **post-dominated on all paths from entry** by the uniqueness guard:
    ```swift
    if !isKnownUniquelyReferenced(&self._storage) {
        self._storage = self._storage.copy()
    }
    ```
    (or an equivalent `guard isKnownUniquelyReferenced(&self._storage) else { ... }` / helper `ensureUnique()` that performs this exact check before any write).
- **Soundness check**: If ANY setter or mutating method writes to `self._storage.<field>` without first executing the uniqueness guard, LemmaSwift **rejects `W`** with an explicit CoW aliasing error:
  > `Cannot model CoW struct 'W': mutation of '_storage.<field>' is not preceded by an isKnownUniquelyReferenced uniqueness copy`

### Condition 5: No Reference Identity (`===` / `!==`) Observation
- No method on `W` or `S` observes pointer identity (`===`, `!==`, `ObjectIdentifier`), because sharing vs. copying `_storage` must remain unobservable!
- (The sole allowed reference-count query is the `isKnownUniquelyReferenced(&self._storage)` guard in Condition 4.)

### Condition 6: Equality and Hashing Consistency
- If `W` synthesizes `Equatable`/`Hashable` over `_storage: S`, then `S`'s `==` and `hash(into:)` must satisfy the rules in [DESIGN_CUSTOM_EQUATABLE.md](DESIGN_CUSTOM_EQUATABLE.md) (e.g., `HTTPResponse.PseudoHeaderFields._Storage.==` compares `lhs.status == rhs.status` and ignores `reasonPhrase`, which is a verified custom `Equatable`!).

---

## 4. Lowering Rules (Once Conditions 1–6 Pass)

1. **Datatype representation**: Flatten `S`'s fields into `W`'s Dafny datatype (or represent `S` as a pure Dafny datatype `Make_Storage(...)` wrapped inside `W`). Keeping `Make_Storage(...)` as a pure Dafny datatype is even simpler because `self._storage.field` lowers identically to nested struct projection!
2. **`if !isKnownUniquelyReferenced(&self._storage) { self._storage = self._storage.copy() }`**:
   - Since `Copy_S(s) == s` (Condition 3) and no pointer identity is observed (Condition 5), the uniqueness check is a **semantic no-op** on the value model and erases cleanly to an empty statement (or `assert true;`)!
3. **`self._storage.field = rhs`**:
   - Lowers to functional record update `self := self.(_storage := self._storage.(field := rhs));`.
4. **Property setters (`set { ... }`)**:
   - Pair with LemmaSwift's computed-property setter verification (`mutating` lowering taking `newValue` and updating `self`).

---

## 5. Limitations & Non-Goals

- **Multi-threaded `@unchecked Sendable` race verification**: CoW soundness assumes Swift's standard value-type exclusivity rules (no concurrent unsynchronized mutation of the same `var` binding). Condition 4 guarantees that concurrent *reads* of shared copies alongside a *write* to a distinct copy never race on `_storage` because `isKnownUniquelyReferenced` returns `false` when shared and triggers a private copy.
- **General mutable reference graphs**: Cyclic object graphs, shared observable mutable classes (like `ReplayWindow`), and weak/unowned references remain out of scope here (see [DESIGN_MUTABLE_FINAL_CLASS.md](DESIGN_MUTABLE_FINAL_CLASS.md)).
- **`ManagedBuffer` / tail-allocated unsafe CoW**: Swift stdlib `Array`/`Dictionary` internals using `ManagedBuffer` and raw pointer arithmetic require separate unsafe-buffer modeling (see [DESIGN_SPAN_AND_BYTE_BUFFERS.md](DESIGN_SPAN_AND_BYTE_BUFFERS.md)).

---

## 6. Testing Strategy

- **Positive tests**:
  - `HTTPResponse.PseudoHeaderFields`-style CoW struct with `init`, getter, guarded setter, and `copy()`. Verify preconditions, value preservation, and independence of two copies (`var b = a; b.x = 2; assert a.x == 1`).
  - Helper `private mutating func ensureUnique()` factored out of setters.
- **Negative tests (must be rejected)**:
  - Setter mutates `self._storage.x = newValue` **without** `isKnownUniquelyReferenced` guard -> rejected by Condition 4!
  - `copy()` returns `self` instead of allocating a fresh `_Storage` -> rejected by Condition 3!
  - Method leaks `self._storage` as a return value or compares `lhs._storage === rhs._storage` -> rejected by Conditions 2 and 5!
  - `_Storage` is `internal` (not `private`) or non-`final` -> rejected by Condition 1!
