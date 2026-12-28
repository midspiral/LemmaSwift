# Design: Swift Generics Verification

> **Status:** Partially Implemented (Stages 0–3 implemented in `tools/src/`; Stage 4 arbitrary protocol bounds proposed in [DESIGN_PROTOCOLS.md](proposals/DESIGN_PROTOCOLS.md))  
> **Reference:** [SUBSET.md §Declarations and calls](SUBSET.md#declarations-and-calls), [SUBSET.md §Stored structs and value methods](SUBSET.md#stored-structs-and-value-methods)  
> **Implementation:** [`tools/src/Frontend/nominals.swift`](../tools/src/Frontend/nominals.swift), [`tools/src/Frontend/types.swift`](../tools/src/Frontend/types.swift), [`tools/src/Frontend/resolve.swift`](../tools/src/Frontend/resolve.swift), [`tools/src/Frontend/expressions.swift`](../tools/src/Frontend/expressions.swift), [`tools/src/Core/dafny.swift`](../tools/src/Core/dafny.swift)  
> **Tests:** [`tools/test-verification.sh`](../tools/test-verification.sh), [`tools/test-ls-b18.sh`](../tools/test-ls-b18.sh), [`tools/test-structs.sh`](../tools/test-structs.sh)

---

## 1. Problem Statement

"Generic support" spans four distinct verification problems:

| Problem | Swift example | Required evidence / representation |
| --- | --- | --- |
| **P1 — Parametric declarations** | `func identity<T>(_ x: T) -> T` | Scope an opaque caller-chosen type parameter `<T>` end-to-end into Dafny; prove once for all admitted `T`. |
| **P2 — Compiler-bound calls & generic owners** | `identity(1)`, `struct Box<T>`, `extension Box where T == Void` | Preserve compiler-selected overload, USR identity, type substitutions (including `Void`), and generic nominal shapes without re-implementing Swift type inference. |
| **P3 — Structural `Equatable` / `Hashable` constraints** | `func contains<T: Equatable>(...)`, `where T: Hashable` | Lower structural equality/key requirements to Dafny `T(==)` while enforcing at every concrete call site that the substituted type has verified structural equality/hashability. |
| **P4 — Arbitrary protocol constraints & witnesses** | `func sort<T: Comparable>(...)`, associated types, custom `==` | Carry explicit witness records and protocol laws (cannot be represented by Dafny type characteristics alone). |

---

## 2. Fundamental Swift–Dafny Differences

Both languages write `<T>`, but their generic models diverge sharply:

| Dimension | Swift | Dafny 4.11 | LemmaSwift rule |
| --- | --- | --- | --- |
| Type parameter | Implicit `Copyable`; caller-chosen | Type parameter with characteristics (`(==)`, `(0)`, `(!new)`) | Native `<T>` is sound for parametric, copy-insensitive value code. |
| Equality bound | `T: Equatable` dispatches through a possibly custom witness | `T(==)` enables Dafny structural equality | Admit `T: Equatable` / `T: Hashable` → `T(==)` **only** because every concrete type admitted by LemmaSwift's closed structural gate ([DESIGN_SWIFT_HASHABLE.md](DESIGN_SWIFT_HASHABLE.md)) has structural equality/hashing. Custom `==` is rejected fail-closed at call sites and nominal boundaries. |
| Type inference & overloads | Joint constraint solver over overloads, conversions, and extensions | Independent backend type inference | Never re-infer in LemmaSwift; consume compiler-resolved USRs and canonical instantiated types from `swiftc` + SourceKit ([DESIGN_ARCHITECTURE.md](DESIGN_ARCHITECTURE.md)). |
| Opaque / existential types (`some P`, `any P`) | Existential packaging / reverse generics | Not equivalent to a plain type parameter | Rejected fail-closed (except the closed zero-axiom `any Error` model in [DESIGN_THROWS.md](DESIGN_THROWS.md)). |
| Ownership & packs | `~Copyable`, `borrowing`, `consuming`, parameter packs | No direct equivalent | Reject `~Copyable` and parameter packs; unwrap benign stdlib ownership qualifiers (`borrowing`/`consuming`) only on modeled value operations. |

---

## 3. What Is Implemented Today (Stages 0–3)

The flat compiler-backed `tools/` frontend has implemented P1, P2, and P3:

| Stage | Capability | Status | Key details |
| --- | --- | --- | --- |
| **Stage 0** | Parametric free functions (`func f<T>(...)`) | **Implemented** | Native Dafny `<T>` on declarations, companion `*_ensures` lemmas, and `*_pure` slots. |
| **Stage 1** | Compiler-backed identity & substitution (`swiftc` + SourceKit) | **Implemented** | Replaces the historical syntax-only resolver; SourceKit provides resolved declaration USRs, overload selection, and concrete instantiated expression types ([DESIGN_ARCHITECTURE.md](DESIGN_ARCHITECTURE.md)). |
| **Stage 2** | Generic calls, generic value-type owners, and specialized typealiases | **Implemented** | Compiler-bound calls to generic free functions and methods; generic `struct` and `enum` datatypes (`struct History<State>`, `enum Tree<T>`); generic `Void` arguments (`Box<Void>`); specialized generic `typealias`es (`typealias IntBox = Box<Int>`). |
| **Stage 3** | `Equatable`/`Hashable` bounds & constrained extensions | **Implemented** | `T: Equatable`, `T: Hashable`, generic `where` clauses (`where T: Equatable`, `where T: Hashable`), and constrained extensions (`extension Box where T == Void`, `extension Box where T: Equatable` / `Hashable`). Lowered to Dafny `T(==)` with concrete call-site structural-equality/hashability checks. |
| **Stage 4** | Arbitrary user/stdlib protocols, associated types, custom witnesses | **Proposed** | Designed in [DESIGN_PROTOCOLS.md](proposals/DESIGN_PROTOCOLS.md) (explicit witness-passing records). |
| **Stage 5** | Existentials (`any P`), opaque returns (`some P`), parameter packs, `~Copyable` | **Deferred** | Rejected fail-closed; each requires an independent semantic design. |

---

## 4. Key Implementation Invariants

1. **Structural-equality soundness for `T(==)`:**
   - Mapping `T: Equatable` / `T: Hashable` to Dafny `T(==)` is sound **precisely because** LemmaSwift's nominal and type gates forbid custom `static func ==` and custom `hash(into:)` on all modeled types ([DESIGN_SWIFT_HASHABLE.md](DESIGN_SWIFT_HASHABLE.md)).
   - The moment a future stage admits custom `Equatable` or `Hashable` conformances, generic `T: Equatable` / `T: Hashable` must transition to witness-passing ([DESIGN_PROTOCOLS.md](proposals/DESIGN_PROTOCOLS.md)) rather than `T(==)`.
2. **Constrained extensions (`nominals.swift`, `resolve.swift`):**
   - `isSupportedExtensionWhereClause` admits `where T == Void`, `where T: Equatable`, and `where T: Hashable` (and empty conditional conformance extensions like `extension Box: Codable where T: Codable {}` without disabling structural equality).
   - Extensions with unsupported protocol constraints or non-type-parameter requirements fail closed.
3. **Zero re-inference:**
   - At generic call sites and constructor invocations, SourceKit supplies the resolved callee USR and instantiated argument/result types. If SourceKit cannot supply a canonical type fact, translation fails rather than guessing from source spelling.
4. **Compiler-checked generic specifications:**
   - `SpecificationSource` ([`resolve-specs.swift`](../tools/src/Compiler/resolve-specs.swift)) mirrors the enclosing declaration's generic parameter list and `where` clause onto the synthesized `__lemma_*` helper functions so `swiftc` typechecks contracts inside the exact generic scope.

---

## 5. Next Step: Arbitrary Protocols (Stage 4)

The full design for user-defined and standard-library protocol constraints (`Comparable`, `AdditiveArithmetic`, custom protocols, associated types, and conditional conformances via explicit Dafny witness records) lives in [DESIGN_PROTOCOLS.md](proposals/DESIGN_PROTOCOLS.md). For the historical Stage 0 standalone free-function design in the pre-migration `toolchain/` verifier, see [archive/DESIGN_GENERIC_FREE_FUNCTIONS.md](archive/DESIGN_GENERIC_FREE_FUNCTIONS.md).
