# Swift generic verification design

Status (2026-08-25): **proposed; not implemented on `main`**. This document enables no new
verification capability. It defines the semantic target before generic verification is merged.
[PR #15](https://github.com/midspiral/LemmaSwift/pull/15) is prototype evidence for one narrow
stage, not the current product boundary.

## 1. Decision

LemmaSwift must not assume that a Swift generic relationship is preserved merely because Dafny
accepts similar angle-bracket syntax. Swift and Dafny have different rules for subtyping,
conformance, equality, variance, ownership, reference identity, and type inference.

The governing rule is:

> Unless a construct is a closed, separately modeled primitive, preserve every compiler-selected
> reference, requirement, conformance, substitution, and conversion explicitly. If Verification IR
> cannot express required evidence faithfully, LemmaSwift rejects the declaration or reference.

Non-negotiable invariants:

- source spellings never substitute for required compiler binding identities;
- generic requirements are compile-time type facts, never Dafny value-level preconditions;
- protocol capabilities use compiler-resolved conformance evidence, never backend characteristics;
- source calls use compiler-selected substitutions and conversions, never LemmaSwift re-inference;
- missing, stale, or unsupported required evidence prevents a successful Typed module.

The first admission is therefore deliberately small: standalone, source-unconstrained generic free
functions whose type parameters are used opaquely. (Swift's implicit constraints, including
`Copyable`, still apply.) Generic calls, explicit bounds, and generic owners need more than a
textual `T` before they can support a Swift-semantics proof claim.

## 2. Translation flow

A flowchart is more useful than a sequence diagram here: generic translation is a static evidence
pipeline, not a runtime conversation between objects. This is the target pipeline from Stage 3:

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

Stage 2 takes a narrower syntax-only path: opaque transport and a closed set of modeled sequence
operations, with calls, imports, macros, overloads, and ambiguous owners barred. Calls and
constraints require the binding artifact, which records the compiler and flags, active branches,
macros, imports, declaration identities, selected overloads and members, substitutions,
conversions, and conformance evidence. Those inputs become proof-freshness inputs. Syntax-only
name lookup is never a fallback for a feature whose semantics depend on compiler binding.

## 3. Swift and Dafny are not the same generic system

Swift bounds are written with forms such as `<T: Foo>` and `where C.Element: Foo`; superclass,
protocol-composition, and same-type requirements are also available. Swift separately models
caller-chosen constrained parameters, opaque `some Foo` types, and runtime-boxed `any Foo`
existentials. Those distinctions must remain explicit in the translation.

| Swift meaning | Tempting Dafny encoding | Design decision |
|---|---|---|
| Source-unconstrained `T` in a pure pass-through function | Dafny `<T>` | Near match only while `T` remains opaque and the body observes no unsupported capability. |
| A same-type requirement such as `C.Element == D.Element` | A Boolean `requires` or axiom | Canonicalize both dependent projections as one type term. Type equality is not a value proposition. |
| `T: P` | Dafny trait, subset type, or predicate | None is equivalent. Carry abstract requirement evidence, later instantiated with a resolved concrete or conditional conformance. |
| `T: Equatable` | Dafny `T(==)` | Refused. `(==)` permits Dafny runtime equality; it does not denote Swift's conformance-provided, possibly custom, `==`. |
| `T: SomeClass` | Dafny trait extension | Deferred with classes: Swift reference identity, inheritance, overriding, and dispatch need a dedicated model. |
| Associated type `C.Element` | A second unrelated type parameter | Represent a dependent type term and bind it through the conformance evidence. |
| Parameter-position `some P` | A fixed hidden Dafny type | This is caller-chosen unnamed generic sugar; it still needs modeled constraint evidence. |
| Result/property `some P` | An unconstrained Dafny type parameter | Deferred. Swift fixes one hidden underlying type expression per boundary, instantiated by enclosing generic arguments; a function type parameter is caller-chosen. |
| `any P` | A Dafny trait reference | Deferred. Swift boxes a runtime-chosen value plus conformance evidence, including value types. |
| Swift subtype/conversion relation | Reuse Dafny subtyping | Never assumed. Swift includes inheritance, existential erasure, optional injection, special collection rules, and function variance; its documented subtype relation is not always transitive. |
| Generic constructor variance | Copy Dafny variance/cardinality markers | Start invariant and choose Dafny cardinality independently from the encoded representation. Neither proves a Swift conversion. |
| `~Copyable`, borrowing, consuming, and ownership rules | Dafny `(0)` or `(!new)` | Refused initially. Stage 2 permits only copy-insensitive opaque use under Swift's normal implicit `Copyable` bound; Dafny's characteristics mean different things. |
| Conditional or imported conformance | A globally available axiom | Require a versioned verified summary or record explicit trust; otherwise reject. |

The central concern is correct: **Swift subtyping is not automatically conserved in Dafny**. An
accepted conversion must arrive from the pinned Swift compiler as a bound conversion node, and its
Dafny lowering must preserve the relevant value, identity, and dispatch behavior.
Initially, every parameterized nominal is treated invariantly unless a compiler-bound, specifically
modeled conversion says otherwise; without one, only exact canonical types are accepted.

Dafny subset types are value sets restricted by predicates; they are not Swift protocol
conformances. Dafny traits are reference-type supertypes that classes and traits extend; Swift
protocols can be adopted by structs and enums and select requirement implementations. These are
different mechanisms despite similar interface vocabulary.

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

## 5. Current and prototype status

| Capability | `main` today | PR #15 prototype | Target |
|---|---:|---:|---|
| Extract generic parameter names into Raw signatures | Yes; requirements are not preserved | Same | Replace names with stable identities and structured requirements. |
| Verify a selected generic declaration | No; semantic resolution rejects it | Standalone unconstrained verified free functions only | Parametric declaration support with explicit boundaries. |
| Carry a generic parameter through Typed/Verification IR | No | Yes | Versioned, canonical generic signatures. |
| Emit native Dafny `<T>` on source declarations and companion lemmas | No | Yes | Keep for faithfully parametric declarations. |
| Verify `setAt<T>` / `removeAt<T>` fixtures | No | Yes, after additions-only logical bodies and loop proofs | Evidence for declarations, not shipped callable APIs. |
| Call a verified generic function from Swift source | No | No; deliberately fail-closed | Requires compiler-bound target identity and substitutions. |
| Constraints, `where`, associated types, or protocol witnesses | No | No | Staged after the binding artifact. |
| Generic methods, structs, enums, extensions, classes, or actors | No | No | Value-type owners first; reference types later. |
| Existentials, opaque types, packs, or noncopyable parameters | No | No | Separate semantic designs. |

PR #15 demonstrates that an opaque parameter can traverse the complete IR and emit as Dafny `<T>`.
It verifies standalone sequence helpers with real Dafny, but does **not** establish Swift call
resolution, instantiation, constraints, or call-site use of generic APIs. Until this design is
approved, that branch remains prototype evidence rather than the specification.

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

1. **Approve this semantic boundary.** Pin counterexamples for custom equality, overload capture,
   collection conversion, existential erasure, and class dispatch.
2. **Parametric declarations.** Rework the PR #15 prototype against current schemas; admit only
   standalone unconstrained free functions, with conservative import/macro/owner/call barriers.
3. **Compiler-bound source layer.** Produce and hash declaration/reference identities,
   substitutions, conversions, conformances, imports, flags, and macro-expanded source.
4. **Same-type requirements.** Add canonical `TypeTerm` unification; reject unsupported terms.
5. **Generic calls.** Use compiler-provided target identity and substitutions, never a second Swift
   inference engine. Imported callees need matching verified summaries or explicit trust.
6. **Protocol evidence.** Start with small pure protocols, then `Equatable`; prove or record every
   law used by a proof.
7. **Generic value-type owners.** Parameterize immutable struct and non-indirect enum IR/Dafny
   datatypes. Re-run construction, validity, equality, and extension analysis under substitution.
8. **Broader semantics.** Add cross-module summaries before relaxing imports; design existentials,
   opaque types, classes, ownership, and packs independently.

Stage 2 requires Raw/IR round trips, adversarial fail-closed cases, and real Dafny verification.
From Stage 3 onward, every stage additionally requires positive compiler-binding fixtures and a
test that missing or stale binding evidence fails closed.

## 8. Open questions

- Which compiler interface should produce the binding artifact: a pinned compiler plugin, SourceKit, SIL, or another serialized form?
- Which Swift conversions can the first Verification IR model faithfully: exact identity only, optionals, collection upcasts, or function conversions?
- What is the smallest backend-neutral evidence representation that supports associated types and default implementations without unproved laws?
- How are verified generic signatures and conformance proofs versioned across module boundaries?
- Can the declaration-only stage remain useful enough while source generic calls stay rejected?

## 9. Primary references

- Swift: [Generics](https://docs.swift.org/swift-book/documentation/the-swift-programming-language/generics/), [Protocols as types](https://docs.swift.org/swift-book/documentation/the-swift-programming-language/protocols/), and [Types](https://docs.swift.org/swift-book/documentation/the-swift-programming-language/types/).
- Swift compiler: [type-checker design](https://github.com/swiftlang/swift/blob/main/docs/TypeChecker.md) and [ABI generic/witness metadata](https://github.com/swiftlang/swift/blob/main/docs/ABIStabilityManifesto.md).
- Dafny 4.11: [type parameters, characteristics, variance, subset types, and traits](https://dafny.org/v4.11.0/DafnyRef/DafnyRef).
- LemmaScript precedent: [generic extern source](https://github.com/midspiral/LemmaScript/blob/main/examples/genericExtern.ts) and [generated Dafny](https://github.com/midspiral/LemmaScript/blob/main/examples/genericExtern.dfy.gen).
