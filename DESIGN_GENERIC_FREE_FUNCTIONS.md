# Historical standalone generic free-function design

> This is the earlier Stage 0 design, not the current acceptance matrix.
> The flat frontend also supports compiler-bound generic free-function calls;
> see [Declarations and calls](Docs/SUBSET.md#declarations-and-calls).
> The restrictions and implementation paths below record the previous verifier.

Status: Stage 0 merged in [PR #15](https://github.com/midspiral/LemmaSwift/pull/15); constrained generics are not implemented.

This document records the Stage 0 generic declaration boundary in the previous
verifier, including its proof claim and refusal matrix. The broader design for calls,
constraints, conformance evidence, and generic owners lives in
[DESIGN_SWIFT_GENERICS.md](DESIGN_SWIFT_GENERICS.md). For the user-facing language subset, see
[SUBSET.md](Docs/SUBSET.md). For the complete Swift-to-Dafny translation, see
[SEMANTIC_TRANSLATION.md](Docs/SEMANTIC_TRANSLATION.md).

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
| IR | Raw IR preserves names/type syntax; Typed and Verification IR preserve opaque uses (current schema numbers: [DESIGN.md §6](DESIGN.md)) |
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
| Same-type requirements such as `where C.Element == T` | Same constraint diagnostic | Structural generic requirements and type unification |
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

## 7. Expansion boundary

Stage 0 does not define how Swift calls, constraints, conformances, conversions, subtyping, or
generic owners should map to Dafny. [DESIGN_SWIFT_GENERICS.md](DESIGN_SWIFT_GENERICS.md) owns that
future semantic model and delivery sequence. Until a later stage lands, the refusal matrix above is
part of the proof claim rather than a temporary approximation.

## 8. Verification evidence

Evidence spans extraction, both IRs, negative soundness regressions, additions-only validation,
and real Dafny verification. Primary end-to-end fixtures are
[`GenericFunctionDafnyTests.swift`](toolchain/Tests/LemmaSwiftEndToEndTests/GenericFunctionDafnyTests.swift)
and
[`GenericSequenceHelperEndToEndTests.swift`](toolchain/Tests/LemmaSwiftEndToEndTests/GenericSequenceHelperEndToEndTests.swift).
