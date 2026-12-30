# LemmaSwift Documentation Index

All repository documentation lives in `Docs/`. Documents are grouped by role: **Reference** docs describe what `tools/` accepts and does today; **Design** docs explain *why* each subsystem is modeled the way it is (with **Proposals** that are intentionally not yet implemented clearly marked with *Proposal*); and **Archive** holds frozen pre-migration documents from the removed `toolchain/` verifier.

---

## Reference (Current Behavior)

| Document | Purpose |
| --- | --- |
| [GET_STARTED_IOS.md](GET_STARTED_IOS.md) | Concise quickstart for building an iOS app with a coding agent (`Core` / `App` split, `lemmaswift.toml`, `AGENTS.md` rules, and verification loop). |
| [SEMANTICS.md](SEMANTICS.md) | **Authoritative formal semantics, representation invariants, proof claim, and TCB boundaries (cross-linked to `tools/src/Core/` and `Trust/`).** |
| [SUBSET.md](SUBSET.md) | Authoritative acceptance matrix for the Value-Semantics Core (types, expressions, statements, contracts, workspaces). |
| [SUBSET_TSPL.md](SUBSET_TSPL.md) | Chapter-by-chapter mapping of *The Swift Programming Language* (TSPL) against LemmaSwift's verified core. |
| [ANNOTATIONS.md](ANNOTATIONS.md) | `//@` directive placement, contract syntax, and specification dialect reference. |
| [SEMANTIC_TRANSLATION.md](SEMANTIC_TRANSLATION.md) | High-level Swift-to-Dafny proof claim and lowering semantics. |
| [DIAGNOSTICS.md](DIAGNOSTICS.md) | Interpreting Swift compiler, LemmaSwift frontend, and Dafny verification errors. |
| [CODEBASE_MAP.md](CODEBASE_MAP.md) | File-by-file map of [`tools/src/`](../tools/src/) and translation flow. |
| [PROOF_PATTERNS.md](PROOF_PATTERNS.md) | Practical Dafny proof and `swiftChecked` verification recipes. |
| [ISSUES.md](ISSUES.md) | Catalogue of known soundness issues, trust boundaries, and resolved soundness fixes. |
| [ISSUES_FROM_STUDY.md](ISSUES_FROM_STUDY.md) | Prioritized improvements (`KS-01`–`KS-11`) surfaced by the KitchenScale Plain Swift vs. LemmaSwift iOS case study. |

---

## Design Docs

### Implemented & Partially Implemented

| Document | Status | Scope |
| --- | --- | --- |
| [DESIGN_ARCHITECTURE.md](DESIGN_ARCHITECTURE.md) | **Implemented** | Flat `tools/` pipeline, `dladdr`-paired `swiftc` + `sourcekitdInProc`, immutable source snapshots, compiler-checked `SpecificationSource`, and typed `BuiltinOp` IR. |
| [DESIGN_WORKSPACE_AND_PROOFS.md](DESIGN_WORKSPACE_AND_PROOFS.md) | **Implemented** | `.dfy.gen` / `.dfy` additions-only `ProofMerge`, `proofFiles`, `proof-manifest.json` freshness, `//@ pure` / `//@ opaque`, and on-demand `__LemmaSwiftSupport.dfy`. |
| [DESIGN_VALUE_SEMANTICS.md](DESIGN_VALUE_SEMANTICS.md) | **Implemented** | Struct/enum datatype lowering, `init`/`init?`, raw-value enums, `mutating` + `\old(...)`, single-eval `.optionalMatch`, `switch`, custom `<`/`-`/`+`, and `//@ extern` + `IgnoredExternArgValidator`. |
| [DESIGN_SWIFT_CHECKED.md](DESIGN_SWIFT_CHECKED.md) | **Implemented** | `swiftChecked` vs `mathematical`, fixed-width integers, zero-axiom pure-arithmetic bitwise, recursive validity invariants, `Foundation.Data` `startIndex`, `ArraySlice`, and `T.random(in:)`. |
| [DESIGN_SWIFT_STRINGS.md](DESIGN_SWIFT_STRINGS.md) | **Partially Implemented** | Named text profiles: implemented `opaque` (canonical NFC Unicode, zero axioms) and `asciiNoCR` (`String.Index`, `Character`, `<`, radix parsing); deferred `utf8Bytes`/`unicodeNFC`/`grapheme`. |
| [DESIGN_SWIFT_HASHABLE.md](DESIGN_SWIFT_HASHABLE.md) | **Partially Implemented** | Synthesized `Equatable`/`Hashable` gate, `Set`/`Dictionary`/`MapFromSeq`, pure inline collection closures, `for-in` `\index`; custom `==`/`hash(into:)` proposed in [DESIGN_CUSTOM_EQUATABLE.md](proposals/DESIGN_CUSTOM_EQUATABLE.md). |
| [DESIGN_SWIFT_GENERICS.md](DESIGN_SWIFT_GENERICS.md) | **Partially Implemented** | Stages 0–3 implemented (generic free functions/calls, `Equatable`/`Hashable` bounds, `where` clauses, generic nominals, constrained extensions); Stage 4 protocols proposed in [DESIGN_PROTOCOLS.md](proposals/DESIGN_PROTOCOLS.md). |
| [DESIGN_THROWS.md](DESIGN_THROWS.md) | **Implemented** | Typed `throws(E)` / `Result<T, E>` and untyped `throws` (`any Error` via zero-axiom `SwiftAnyError`). |
| [DESIGN_OPAQUE_TYPES.md](DESIGN_OPAQUE_TYPES.md) | **Implemented** | Built-in `Foundation.UUID` and audited `//@ extern opaque(...)` types (`LS-B16`). |
| [DESIGN_STUB_MODULES.md](DESIGN_STUB_MODULES.md) | **Implemented** | `stubModules` and fail-closed compilation-boundary isolation (`D1`). |
| [DESIGN_BROWNFIELD_IOS.md](DESIGN_BROWNFIELD_IOS.md) | **Implemented** | Cross-cutting summary of comments-only in-place iOS verification invariants and features. |

### Proposals (Intentionally Not Yet Implemented)

These documents are forward-looking design proposals staged under [`Docs/proposals/`](proposals/) for review before implementation; none of them are implemented in `tools/` yet.

| Document | Status | Scope |
| --- | --- | --- |
| [proposals/DESIGN_PROTOCOLS.md](proposals/DESIGN_PROTOCOLS.md) | ***Proposal*** | Static-dispatch value protocols, associated types, and zero-axiom Dafny witness-passing (Generics Stage 4). |
| [proposals/DESIGN_COW_STORAGE.md](proposals/DESIGN_COW_STORAGE.md) | ***Proposal*** | Copy-on-Write (`_Storage` + `isKnownUniquelyReferenced`) structs lowered to value datatypes. |
| [proposals/DESIGN_CUSTOM_EQUATABLE.md](proposals/DESIGN_CUSTOM_EQUATABLE.md) | ***Proposal*** | Verified custom `Equatable` (`static func ==`), expression-pattern `switch`, and `Equatable`/`Hashable` law checking. |
| [proposals/DESIGN_INOUT_AND_WRAPPING_ARITHMETIC.md](proposals/DESIGN_INOUT_AND_WRAPPING_ARITHMETIC.md) | ***Proposal*** | Value-type `inout` parameters, wrapping modular arithmetic (`&+`, `&-`, `&*`), truncating conversions, and bit rotations. |
| [proposals/DESIGN_MUTABLE_FINAL_CLASS.md](proposals/DESIGN_MUTABLE_FINAL_CLASS.md) | ***Proposal*** | Mutable value-field `final class` types under exclusive-ownership / value-state lowering. |
| [proposals/DESIGN_SPAN_AND_BYTE_BUFFERS.md](proposals/DESIGN_SPAN_AND_BYTE_BUFFERS.md) | ***Proposal*** | `borrowing Span<UInt8>`, `String.utf8` byte views, and bounded scratch-buffer initializers. |
| [proposals/DESIGN_STDLIB_EXTENSIONS.md](proposals/DESIGN_STDLIB_EXTENSIONS.md) | ***Proposal*** | Verified extensions on standard-library and external modeled types (`Array`, `Int`, `Data`, `String`, etc.). |
| [proposals/DESIGN_TYPE_INVARIANTS.md](proposals/DESIGN_TYPE_INVARIANTS.md) | ***Proposal*** | Nominal `//@ invariant` encapsulation and SILGen-backed `Codable`/`Decodable` verified-factory delegation boundary ([§4](proposals/DESIGN_TYPE_INVARIANTS.md#4-codable-and-decodable-boundary-gate)). |

---

## Archive (Historical / Pre-Migration)

Frozen documents from the removed `toolchain/` verifier and early planning, retained under [`Docs/archive/`](archive/) for historical context only:

- [archive/ARCHITECTURE1.md](archive/ARCHITECTURE1.md) — early one-page pipeline and seam-map draft (superseded by [DESIGN_ARCHITECTURE.md](DESIGN_ARCHITECTURE.md) and [CODEBASE_MAP.md](CODEBASE_MAP.md)).
- [archive/DESIGN_PRE_MIGRATION.md](archive/DESIGN_PRE_MIGRATION.md) — pre-migration `toolchain/` architecture (replaced by [DESIGN_ARCHITECTURE.md](DESIGN_ARCHITECTURE.md)).
- [archive/GEN_ROADMAP.md](archive/GEN_ROADMAP.md) — early Dafny generation roadmap.
- [archive/DESIGN_GENERIC_FREE_FUNCTIONS.md](archive/DESIGN_GENERIC_FREE_FUNCTIONS.md) — historical Stage 0 standalone generics design (superseded by [DESIGN_SWIFT_GENERICS.md](DESIGN_SWIFT_GENERICS.md)).
- [archive/LEMMA_SWIFT_DAFNY_PLAN.md](archive/LEMMA_SWIFT_DAFNY_PLAN.md) — initial pre-release engineering plan.
- [archive/ARRAY_PREDICATES_ROADMAP.md](archive/ARRAY_PREDICATES_ROADMAP.md) — early array-predicate slice roadmap (superseded by [DESIGN_SWIFT_HASHABLE.md](DESIGN_SWIFT_HASHABLE.md)).
- [archive/TALKTIMER_PAIN_POINTS.md](archive/TALKTIMER_PAIN_POINTS.md) — historical Talk Timer port pain-point register.
