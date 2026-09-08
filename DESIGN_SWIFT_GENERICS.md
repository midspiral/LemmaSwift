# Swift generic verification design

Status (2026-08-26): **proposed expansion beyond the implemented declaration boundary**. This
document enables no new verification capability. [PR #15](https://github.com/midspiral/LemmaSwift/pull/15)
merged standalone, source-unconstrained generic free-function verification; the exact current
boundary is specified in [DESIGN_GENERIC_FREE_FUNCTIONS.md](DESIGN_GENERIC_FREE_FUNCTIONS.md).

## 1. Problem statement

“Generic support” is not one feature. LemmaSwift must solve three independent proof problems:

| Problem | Swift example | Required evidence or representation |
|---|---|---|
| **P1 — Declaration polymorphism** | `func identity<T>(_ value: T) -> T` | Scope an opaque caller-chosen type through semantic analysis, both IRs, and Dafny; prove the body once for every admitted `T`. |
| **P2 — Call binding and instantiation** | `identity(1)` | Preserve the exact overload, `T ↦ Int` substitution, implicit conversions, and conformance evidence selected by Swift. |
| **P3 — Constrained semantics** | `func same<T: Equatable>(_ a: T, _ b: T) -> Bool` | Represent permitted operations, abstract or resolved conformance evidence supplying them, associated types, dependent requirements, and any laws the proof uses. |

Solving P1 does not solve P2 or P3. PR #15 implements only P1 for standalone,
source-unconstrained free-function declarations; it deliberately rejects Swift call sites and
constraints. Its `setAt<T>` / `removeAt<T>` proofs establish parametric declarations, not callable
generic APIs. Generic owners, opaque/existential types, packs, and cross-module use compose these
problems and remain later work.

## 2. Fundamental differences between Swift and Dafny

Both languages spell a type parameter as `<T>`, but that syntax is their only simple overlap.

| Dimension | Swift | Dafny | Translation consequence |
|---|---|---|---|
| Type parameter | Caller-chosen; bare parameters normally carry implicit `Copyable` | A backend type parameter with Dafny characteristics | Native `<T>` is sound only for genuinely parametric, copy-insensitive code. |
| Constraints | Protocol, superclass, composition, same-type, and associated-type requirements | Characteristics restrict type parameters; traits and subset types are separate backend mechanisms | Preserve Swift requirements as type facts and conformance evidence, never value-level `requires`. |
| Conformance and dispatch | Generic bodies consume abstract requirement evidence; calls supply forwarded abstract evidence or resolved concrete, conditional, or inherited evidence | No automatic representation of Swift witness selection or default implementations | Carry structured conformance evidence and its dependent conformances. |
| Equality | `T: Equatable` dispatches through the conformance-provided, possibly custom `==` | `T(==)` only enables Dafny runtime equality | Never translate `Equatable` to `(==)` or silently use Dafny equality. |
| Subtyping and conversions | Includes inheritance, existential erasure, optional injection, special collection rules, and function variance; the documented relation is not always transitive | Uses its own class/trait, subset, and declared-variance rules | Preserve each compiler-selected Swift conversion explicitly or reject it. |
| Variance | Comes from specific Swift conversion rules | `+`, `-`, `*`, and `!` describe Dafny variance and cardinality | Start invariant; choose Dafny cardinality from the encoded representation, not Swift syntax. |
| Opaque and existential types | Parameter `some P` is caller-chosen sugar; result `some P` is implementation-chosen; `any P` stores a runtime-selected type and conformance | A plain type parameter or trait does not preserve those quantifiers and packages | Model each separately; initially reject all three constrained forms. |
| Inference | Swift jointly selects overloads, substitutions, witnesses, and conversions | Dafny performs independent backend inference | Dafny or LemmaSwift re-inference is not evidence about a Swift call. |
| Ownership | `Copyable`, `~Copyable`, borrowing, consuming, `inout`, and exclusivity | `(0)` and `(!new)` concern initialization and allocation-state dependence | Admit only implicit-`Copyable`, ownership-insensitive use initially. |

The central mismatch is therefore: **Swift subtyping and capabilities are not automatically
conserved in Dafny**. Similar syntax cannot justify a proof about the Swift program.

## 3. Design rule and translation flow

> Unless a construct is a closed, separately modeled primitive, preserve every compiler-selected
> reference, requirement, conformance, substitution, and conversion explicitly. If Verification IR
> cannot express required evidence faithfully, LemmaSwift rejects the declaration or reference.

Consequently, source spellings never replace required identities; constraints never become Dafny
value predicates; calls never use a second inference engine; and missing or stale required evidence
prevents a successful Typed module.

The implemented declaration boundary admits only opaque transport and a closed set of modeled
sequence operations, while barring calls, imports, macros, overloads, ambiguous owners, explicit
constraints, and ownership features. The target pipeline for binding-dependent support is:

```mermaid
flowchart TD
  S["Swift source"] --> C["Pinned swiftc binding artifact"]
  C --> G["Canonical generic environment"]
  G --> T["Typed IR"]
  T --> V["Verification IR: evidence and conversions explicit"]
  V --> D["Dafny 4.11 declarations and obligations"]
  C -->|"missing or stale identity"| R["Reject"]
  G -->|"unsupported requirement"| R
  V -->|"unfaithful Dafny model"| R
```

The binding artifact records the compiler and flags, active branches, macro expansion, imports,
declaration/reference identities, selected overloads and members, substitutions, conversions, and
conformance evidence. Those inputs become proof-freshness inputs; syntax-only lookup is never a
fallback for binding-dependent semantics.

## 4. Proposed backend-neutral model

Names are display data. Identity and requirements use compiler-issued identifiers:

```text
GenericParameterID = (owner declaration ID, depth, index)

TypeTerm =
  parameter(GenericParameterID)
  | nominal(SymbolID, [TypeTerm])
  | dependentMember(TypeTerm, AssociatedTypeID)

GenericRequirement =
  sameType(TypeTerm, TypeTerm)
  | conforms(TypeTerm, ProtocolID)
  | superclass(TypeTerm, TypeTerm)

ConformanceEvidence =
  abstractRequirement(RequirementID)
  | resolved(ConformanceID, substitutions, dependentConformances)

BoundReference =
  target(SymbolID)
  + substitutions([GenericParameterID: TypeTerm])
  + conformances([RequirementID: ConformanceEvidence])
  + conversions([CompilerSelectedConversion])
```

Here, “stable” means deterministic and unique within one pinned binding artifact. Any compiler or
input change invalidates that artifact; these are not assumed to be globally stable ABI symbols.

A `GenericEnvironment` canonicalizes same-type requirements with unification and substitution.
Conflicts or unrepresentable dependent members are errors, never axioms.

Protocol bounds lower through evidence containing only modeled, pure operations, their contracts,
associated-type bindings, dependent conformances, and proved laws. For example, equality in a
`T: Equatable` body calls `eq_T(left, right)` from that evidence, not Dafny's built-in equality. A
custom Swift equality that ignores a field—or even returns `false` for equal-looking values—must
remain possible unless stronger laws were separately proved or trusted.

`Hashable` adds a collection-key equivalence and hash-compatibility obligation; it is not Dafny
`<T(==)>`. [DESIGN_SWIFT_HASHABLE.md](DESIGN_SWIFT_HASHABLE.md) specifies synthesized, custom,
conditional, extension-declared, and imported conformance evidence and the required collection
encodings.

## 5. Current implementation and target status

| Capability | `main` today | Target |
|---|---:|---|
| Extract generic parameter names into Raw signatures | Yes; requirements are detected but not structurally preserved | Replace names with stable identities and structured requirements. |
| Verify a selected generic declaration | Standalone, source-unconstrained verified free functions only | Retain that explicit parametric boundary as later features land. |
| Carry a generic parameter through Typed/Verification IR | Yes, as a declaration-scoped opaque type | Versioned, canonical generic signatures. |
| Emit native Dafny `<T>` on source declarations and companion lemmas | Yes | Keep for faithfully parametric declarations. |
| Verify `setAt<T>` / `removeAt<T>` fixtures | Yes, after additions-only logical bodies and loop proofs | Evidence for declarations, not shipped callable APIs. |
| Call a verified generic function from Swift source | No; deliberately fail-closed | Requires compiler-bound target identity and substitutions. |
| Constraints, `where`, associated types, or protocol evidence | No | Staged after the binding artifact. |
| Generic methods, structs, enums, extensions, classes, or actors | No | Value-type owners first; reference types later. |
| Existentials, opaque types, packs, or noncopyable parameters | No | Separate semantic designs. |

PR #15 demonstrates that an opaque parameter can traverse the complete IR and emit as Dafny `<T>`.
It verifies standalone sequence helpers with real Dafny, but does **not** establish Swift call
resolution, instantiation, constraints, or call-site use of generic APIs.

## 6. LemmaScript precedent and the Swift boundary

LemmaScript already preserves TypeScript generic parameters into Dafny and allows an explicit
backend annotation such as `//@ type S (==)`; its generic extern example emits `S(==)` and an
axiomatic generic function. That is a useful pipeline precedent and a deliberate compromise.

LemmaSwift can reuse the lesson—carry type parameters end to end and make compromises visible—but
must not reinterpret `(==)` as `Equatable`, a protocol bound as a Dafny trait, or a generic extern
as proved Swift behavior. Swift's overload selection, witness selection, conditional conformances,
implicit constraints, and subtyping require compiler evidence that a TypeScript-shaped shortcut
does not provide.

## 7. Delivery stages

0. **Parametric declarations — implemented.** Admit only standalone unconstrained free functions,
   with conservative import/macro/owner/call barriers and native Dafny `<T>` emission.
1. **Compiler-bound source layer.** Produce and hash declaration/reference identities,
   substitutions, conversions, conformances, imports, flags, and macro-expanded source.
2. **Same-type requirements.** Add canonical `TypeTerm` unification; reject unsupported terms.
3. **Generic calls.** Use compiler-provided target identity and substitutions, never a second Swift
   inference engine. Imported callees need matching verified summaries or explicit trust.
4. **Protocol evidence.** Start with small pure protocols, then `Equatable`; prove or record every
   law used by a proof.
5. **Generic value-type owners.** Parameterize immutable struct and non-indirect enum IR/Dafny
   datatypes. Re-run construction, validity, equality, and extension analysis under substitution.
6. **Broader semantics.** Add cross-module summaries before relaxing imports; design existentials,
   opaque types, classes, ownership, and packs independently.

The implemented declaration stage requires Raw/IR round trips, adversarial fail-closed cases, and
real Dafny verification. From the compiler-bound source layer onward, every stage additionally
requires positive compiler-binding fixtures and a test that missing or stale binding evidence fails
closed.

## 8. Open questions

- ~~Which compiler interface should produce the binding artifact: a pinned compiler plugin, SourceKit, SIL, or another serialized form?~~ Decided in [DESIGN_COMPILER_BINDING.md](DESIGN_COMPILER_BINDING.md): use SourceKit for reference/type evidence where it is sufficient, and pinned `swiftc` outputs for selections and witnesses SourceKit does not expose.
- Which Swift conversions can the first Verification IR model faithfully: exact identity only, optionals, collection upcasts, or function conversions?
- What is the smallest backend-neutral evidence representation that supports associated types and default implementations without unproved laws?
- How are verified generic signatures and conformance proofs versioned across module boundaries?
- Can the declaration-only stage remain useful enough while source generic calls stay rejected?

## 9. Primary references

- Swift: [Generics](https://docs.swift.org/swift-book/documentation/the-swift-programming-language/generics/), [Protocols as types](https://docs.swift.org/swift-book/documentation/the-swift-programming-language/protocols/), and [Types](https://docs.swift.org/swift-book/documentation/the-swift-programming-language/types/).
- Swift compiler: [type-checker design](https://github.com/swiftlang/swift/blob/main/docs/TypeChecker.md) and [ABI generic/witness metadata](https://github.com/swiftlang/swift/blob/main/docs/ABIStabilityManifesto.md).
- Dafny 4.11: [type parameters, characteristics, variance, subset types, and traits](https://dafny.org/v4.11.0/DafnyRef/DafnyRef).
- LemmaScript precedent: [generic extern source](https://github.com/midspiral/LemmaScript/blob/main/examples/genericExtern.ts) and [generated Dafny](https://github.com/midspiral/LemmaScript/blob/main/examples/genericExtern.dfy.gen).
