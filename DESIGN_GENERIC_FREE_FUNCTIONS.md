# Standalone generic free-function verification design

Status: Stage 0 implemented in [PR #15](https://github.com/midspiral/LemmaSwift/pull/15); constrained generics are not implemented.

This document is the source of truth for generic verification in LemmaSwift. It records the proof
claim, the current implementation boundary, and the work required before that boundary can expand.
For the user-facing language subset, see [SUBSET.md](Docs/SUBSET.md). For the complete
Swift-to-Dafny translation, see [SEMANTIC_TRANSLATION.md](Docs/SEMANTIC_TRANSLATION.md).

## 1. Problem

A Swift generic declaration describes a family of implementations. Verifying the
`setAt<Element>` test fixture means proving one parametric implementation for every admissible
`Element`, not checking one erased or representative type.

Recognizing `<Element>` is insufficient. LemmaSwift must preserve its scope and capabilities from
Swift extraction through semantic resolution, Typed IR, Verification IR, Dafny emission, and the
final proof. If a constraint, conformance, overload, or owner changes what the Swift declaration
means, the verifier must model that fact or refuse the declaration.

## 2. Verification promise and trust boundary

For an admitted generic declaration, successful verification establishes that:

1. every use of a type parameter resolves to the declaration-scoped opaque type;
2. the body uses only operations available without unmodeled constraints;
3. the generated Dafny declaration has the same ordered type and value parameters;
4. the contract holds for every Dafny type admitted for those parameters; and
5. generated type-validity obligations do not invent properties of an opaque value.

The current proof does **not** establish Swift call-site dispatch, generic type inference, protocol
conformance semantics, class/reference semantics, macro-expanded semantics, or behavior introduced
by imports. Those cases are outside the trust boundary and fail closed.

## 3. Status: implemented and missing

### Implemented now

| Capability | Current behavior |
|---|---|
| Declaration shape | Standalone, unconstrained `//@ verify` free functions with preserved bodies |
| Generic scope | Ordered parameters resolve in signatures, contracts, bodies, and local annotations |
| IR | Raw v9 preserves names/type syntax; Typed v11 and Verification v12 preserve opaque uses |
| Parametric values | Opaque types compose with admitted arrays and optionals; array construction, indexing, append, loops, and return are verified end to end |
| Dafny | Emits native `<T>` parameters on functions, function-by-method forms, and companion lemmas |
| Proofs | Expression bodies verify directly; function-by-method helpers require additions-only logical bodies and invariant edits |
| Inference boundary | Every type parameter must occur in a value parameter for backend-generated self-application |
| `swiftChecked` | Arrays retain their `Int` length bound; no element refinement is invented for opaque `T` |
| Name safety | Shadowing/owner scope are preserved; selected `#if` declarations emit `semantic.eligibility.conditional-compilation`, and relevant conditional competitors remain blockers |
| Evidence | Native Dafny tests verify passthrough/singleton and proof-filled `setAt`/`removeAt` fixtures; these are not shipped callable APIs |

### Still missing or deliberately rejected

| Capability | Current result | Required foundation |
|---|---|---|
| `<T: Protocol>` and `where T: Protocol` | `semantic.eligibility.generic-constraints` | Resolved protocol identity and conformance witnesses |
| Same-type requirements such as `where T == U` | Same constraint diagnostic | Structural generic requirements and type unification |
| Superclass bounds and parameter packs | Same constraint diagnostic | Class/reference semantics or pack-shaped IR and Dafny encoding |
| Unqualified calls to resolved generic functions | `semantic.generics.call-unsupported` | Compiler-resolved callee identity, type arguments, and witnesses |
| Module-like qualified generic spellings | `semantic.call.unknown` | The same binding evidence; textual module qualification is not proof |
| Explicit specialization such as `identity<Int>` | `semantic.eligibility.syntax.genericSpecializationExpr` | Resolved generic-call representation |
| Own generic methods and initializers | `semantic.generics.unsupported-declaration` | Receiver, owner, and substitution semantics |
| Members inheriting generic nominal scope | `semantic.generics.unsupported-owner` | Owner generic environments |
| Unproven extensions or class/actor/protocol owners | `semantic.generics.unproven-extension-owner` or `semantic.owner.unsupported-nominal` | Resolved owner and reference semantics |
| Generic enums and other generic nominal types | `semantic.enum.generic` or unsupported type | Generic nominal declarations and instantiated types |
| Generic `//@ extern` contracts | `semantic.generics.trusted-unsupported` | Sound validity obligations for every concrete instantiation |
| Return-only, duplicate, or reserved parameters | `semantic.generics.not-inferred`, `semantic.generics.duplicate-parameter`, or `semantic.name.reserved` | Explicit semantics or a representable declaration name |
| Equality or scalar operators on `T` | `semantic.equality.unfaithful`, `semantic.integer.required`, or `semantic.unary.unsupported` | A resolved capability or witness; never assumed structurally |
| Static/dependent members such as `T.make` or `T.Nested` | `semantic.generics.metatype-unsupported` or `semantic.type.unsupported` | Associated/member lookup through constraints |
| Callable overload sets | `semantic.callable.overload-unsupported` | Compiler-selected overload identity |
| Modules with explicit imports | `semantic.generics.imports-unsupported` | Imported declaration and extension binding evidence |
| Modules with any attribute syntax or declaration macros | `semantic.generics.macro-expansion-uncertain` | Compiler-expanded declarations and bodies |
| Dafny-reserved or colliding generic names | `DafnyBackendError.unrepresentableName` | A shared source-to-Dafny type-parameter naming policy |
| `some`, `any`, associated types, and conditional conformances | Rejected | Opaque/existential and associated-type IR |

## 4. Key design insight: capabilities require evidence

An unconstrained type parameter is an opaque leaf. It grants identity and transport, but no
operators. A constraint is not decoration: it introduces operations and selects Swift witnesses
that can change runtime meaning.

For example, `T: Equatable` cannot become Dafny `T(==)`. Swift permits a custom `==` that ignores
fields or implements domain-specific equivalence, while Dafny equality is structural. A future
translation must carry the resolved equality witness or admit only a separately justified
structural conformance. Silently using Dafny equality would prove a different program.

## 5. Semantic translation

```mermaid
flowchart LR
    S["Swift generic declaration"] --> R["Raw signature<br/>ordered parameter names"]
    R --> A{"Admitted shape and<br/>complete binding evidence?"}
    A -->|"No"| X["Fail closed<br/>source diagnostic"]
    A -->|"Yes"| T["Typed IR<br/>scoped opaque type"]
    T --> V["Verification IR<br/>backend-neutral generic"]
    V --> D["Dafny declaration<br/>function f&lt;T&gt;"]
    D --> P["Verify for all T"]
```

The rejection branch is part of the design. Raw syntax cannot establish imported overloads,
macro-generated peers, or Swift's selected generic call target, so no successful `TypedModule` or
Verification IR may be produced in those cases.

## 6. Current data model

The implemented spine is intentionally small:

```text
RawCallableSignature.genericParameters: [String]
    ↓ scoped resolution
SemanticType.genericParameter(String)
TypedFunction.genericParameters: [String]
    ↓ verification lowering
VerificationType.genericParameter(String)
VerificationFunction.genericParameters: [String]
    ↓ Dafny emission
function name<T>(...): ...
```

Raw currently preserves names, not constraints. The frontend detects inline bounds, packs, and
`where` requirements and rejects them before semantic resolution so no requirement is erased.

The following invariants govern every extension:

- **G1 — ordered scope:** parameter order and lexical shadowing survive every IR layer;
- **G2 — no erasure:** a requirement is represented explicitly or rejected;
- **G3 — evidence before capability:** operations on `T` require modeled proof evidence;
- **G4 — exact binding:** Stage 0 lacks binding evidence and therefore rejects generic source calls;
- **G5 — no invented validity:** opaque values acquire no concrete range or text predicate;
- **G6 — fail closed:** ambiguity prevents a successful `TypedModule` and Verification IR.

## 7. Design for constrained generics

Constraint support requires compiler-bound identities; names alone are not stable across nested
generic scopes. Constraints should then enter Raw and semantic IR structurally rather than as
source text. Source names become display data; stable IDs carry meaning. Requirements are
compile-time type facts, never value-level Dafny `requires` clauses. The target shape is:

```text
GenericSignature
  parameters: [GenericParameterID(ownerSymbolID, index)]
  requirements:
    - sameType(TypeTerm, TypeTerm)
    - conforms(TypeTerm, resolvedProtocolID)
    - superclass(TypeTerm, resolvedClassID)

BoundReference
  targetSymbolID
  substitutions: [GenericParameterID: TypeTerm]
  conformanceWitnessIDs
```

`conforms` alone is not enough. Typed resolution must also record which requirement supplies each
operator or member, and Verification IR must carry an explicit capability/witness representation.
Generic calls must use compiler-provided substitutions, not LemmaSwift's own inference, and carry
the resolved witnesses. The Dafny backend may then emit witness functions or another verified
dictionary encoding; it must not infer Swift conformance behavior from a type characteristic.

Same-type requirements are the smallest useful next constraint because they can begin as type
unification without granting new operations. Protocol constraints come later. Superclass bounds
remain deferred until LemmaSwift has a class/reference model.

## 8. Roadmap

| Stage | Lands | Status |
|---|---|---|
| 0 | Standalone unconstrained generic free-function declarations and native Dafny `<T>` | Implemented in PR #15 |
| 1 | Compiler-resolved declaration/operator identity and expanded-source provenance | Required next foundation |
| 2 | Structural generic signatures and same-type requirements | Planned |
| 3 | Generic calls for unconstrained and same-type signatures using compiler substitutions | Planned |
| 4 | Explicit verification-protocol capabilities and conformance witnesses | Planned |
| 5 | `Equatable` through the selected witness, never implicit Dafny structural equality | Planned |
| 6 | Generic methods and value-type nominal declarations | Deferred |
| 7 | Cross-module proof summaries, class bounds, existentials, associated types, and packs | Deferred |

Each stage must keep all later syntax rejected. A partially represented requirement is not a
temporary approximation; it is a different proof claim.

## 9. Verification evidence and open questions

Evidence spans extraction, both IRs, negative soundness regressions, additions-only validation,
and real Dafny verification. Primary end-to-end fixtures are
[`GenericFunctionDafnyTests.swift`](toolchain/Tests/LemmaSwiftEndToEndTests/GenericFunctionDafnyTests.swift)
and
[`GenericSequenceHelperEndToEndTests.swift`](toolchain/Tests/LemmaSwiftEndToEndTests/GenericSequenceHelperEndToEndTests.swift).

Before Stage 2 begins, the project must decide:

1. whether supported protocols are an explicit verification allowlist or derived from verified
   protocol requirements;
2. whether `Equatable` uses an explicit witness function or admits only proven structural
   conformances;
3. which Swift compiler interface supplies stable declaration, overload, and conformance identity;
4. how expanded macros and imported modules enter proof provenance; and
5. how schema migration represents generic requirements without invalidating old artifacts
   silently.
