# Design: Verified Initializers, Definite Initialization, and Evaluation Order

> **Status:** Current Architecture & Refactoring Design  
> **Related Issues:** [`SI-15`](ISSUES.md#8-selected-resolved-soundness-issues), [`SI-27`](ISSUES.md#8-selected-resolved-soundness-issues), [`EN-01`](ISSUES.md#summary-table-open-non-soundness-issues--enhancements), [`EN-13`](ISSUES.md#en-13-throwing-initializers-custom-subscripts-property-observers-and-higher-order-closures)  
> **Related Docs:** [DESIGN_THROWS.md](DESIGN_THROWS.md), [DESIGN_VALUE_SEMANTICS.md](DESIGN_VALUE_SEMANTICS.md), [DESIGN_EXTERN.md](DESIGN_EXTERN.md)  
> **Implementation:** [`tools/src/Frontend/extract.swift`](../tools/src/Frontend/extract.swift), [`tools/src/Frontend/resolve.swift`](../tools/src/Frontend/resolve.swift), [`tools/src/Frontend/statements.swift`](../tools/src/Frontend/statements.swift), [`tools/src/Compiler/resolve-specs.swift`](../tools/src/Compiler/resolve-specs.swift), [`tools/src/Frontend/nominals.swift`](../tools/src/Frontend/nominals.swift)

---

## 1. Purpose

Swift initializers have uniquely tricky semantics compared to ordinary functions:
- **Two-phase definite initialization:** stored properties become readable one-by-one before `self` as a whole exists.
- **Stored-property default initializers:** evaluated by Swift *once, in declaration order, before entering a non-delegating initializer body* — even if an early `return nil` fires in a failable initializer (`SI-27`) or a later assignment overwrites the field (`SI-15`) — whereas delegating initializers (`self.init(...)`) leave default evaluation to the delegated-to designated initializer.
- **Multiple syntactic forms:** whole-`self` assignment (`self = ...`), direct stored-field assignments (`self.x = ...` / `x = ...`), branching field assignments (`if cond { x = 1 } else { x = 2 }`), delegating `self.init(...)`, failable `init?` / `init!`, and `extension Foundation.Data` initializers.
- **Future requirements (`EN-13`):** throwing initializers (`init(...) throws`, ubiquitous in `swift-asn1` / `swift-certificates`) and `didSet`/`willSet` observers (which Swift skips during `init`).

Because initializer support grew incrementally across case studies, [`lowerInitializerBody`](../tools/src/Frontend/resolve.swift#L917-L1036) now dispatches across **six separate lowering paths** with overlapping invariants and subtle corner-case gaps. This document records the exact current design, catalogs its concrete bugs and limitations, and evaluates alternatives for unifying initializer lowering.

---

## 2. Current Implementation Status

### 2.1 Extraction & Signature Resolution
- **Extraction (`extract.swift:164-198, 475-482`)**:
  - Selects `InitializerDeclSyntax` carrying `//@ verify` (on `struct`, `enum`, or `extension`, including `extension Foundation.Data`) or `//@ extern` (also allowed on `class` for error types).
  - Rejects `async` and `throws` (`extract.swift:178-182`), init-level generics/where clauses (`174-177`), and parameter attributes/modifiers/variadics on non-extern inits (`183-190`).
  - *Minor gap*: unlike `validateDeclaration` for functions (`extract.swift:21-31`), initializer attributes and access modifiers are not currently allowlist-checked.
- **Signatures (`resolve.swift:613-707`)**:
  - `//@ extern` inits (`618-651`): always modeled as non-failable error constructors returning `.anyError` (see [DESIGN_EXTERN.md](DESIGN_EXTERN.md)).
  - Verified inits (`652-706`): reject opaque owners (`652-654`), treat both `init?` and `init!` identically as `isFailable = true` / `.optional(selfType)` (`688-689`), and synthesize `receiverID = "self#\(initSym.usr)"` (`690`) with `isStatic: true, isMutating: false, allowOld: false`.
- **Unverified memberwise / authored construction (`nominals.swift:709-927`)**:
  - Rejects `willSet`/`didSet` (`773-776`), property wrappers/`lazy` (`763-770`), and memberwise construction of any struct with stored-property default initializers (`872-874`: `"Stored default initializers need explicit evaluation semantics before structural construction"`).
  - Authored unverified inits (`886-927`) are admitted only if `body.statements.count == fields.count` and every statement is a 1-to-1 `self.field = param` bijection (supporting reordered parameters via `fieldOrder`).

### 2.2 The Six Current Lowering Paths (`resolve.swift:709-1036`)

| Path | Trigger | How `self` & Defaults Work | Known Limitations |
| --- | --- | --- | --- |
| **1. `Foundation.Data` init** (`L725-735, 920-922`) | `selfType == .data` | `.declare(receiverID, .data)`; hooks `dataSelfInitStatements` (`statements.swift:250-304`) into `expressionStatement` | Supports branching `self.init` and statements after failable `self.init?` — strictly more flexible than structs! |
| **2. `enum` init** (`L927-933`) | `shape.declaration.kind == .enumeration` | `.declare(receiverID, selfType)`; `self = .case(...)` writes `receiverID` | Does **not** handle delegating `self.init(...)` inside enum inits |
| **3. Struct `wholeSelfInit`** (`L936-954`) | `assignsWholeSelf && !callsSelfInit && (!assignsStoredField \|\| fields.count == 1)` | Evaluates & `.discard`s defaults before body; `.declare(receiverID)`; `statements.swift:1138-1144` rewrites single-field `self.only = v` to `.assign(self, ctor(v))` (`EN-01`) | Multi-field structs mixing `self = ...` and `self.x = ...` fail the guard and fall into stored-field lowering |
| **4. Struct prelude + defaults** (`L955-998`) | Non-whole-`self` struct init | If `!initKind.callsSelfInit`, evaluates all stored defaults **once** in declaration order into `#init_default:<field>` *before* lowering prelude (`SI-27`); prelude accepts `let`/`var`, bool-only `guard`, bare calls, and pure `if`/`switch` | Excludes `guard let` / `guard case` from prelude; if `guard let` precedes `self.init(...)`, delegation fails! |
| **5. Struct delegating `self.init`** (`L737-794, 1000-1015`) | `isSelfInitCall` immediately after prelude | Delegates to verified `init` or memberwise ctor; skips default evaluation (callee runs defaults) | Must be a single top-level statement after prelude (`L1013-1015`); no statements allowed after failable `self.init?` (`L773`); ignores parameter default values (`L749-751`) |
| **6. Struct stored-field init** (`L796-877, 1016-1024`) | Non-delegating struct init | **Fast path**: leading `field = rhs` / `self.field = rhs` + `defaultValues` -> `.construct(ctor, fieldExprs)` then remaining statements with `receiverID` bound.<br>**`missingFields` fallback**: allocates `#init_field:<id>` locals, lowers all remaining statements with `initFieldLocals`, then constructs `receiverID` at end | Several sharp edges listed in §3 below! |

### 2.3 Specification Helper Cloning (`resolve-specs.swift:699-801`)
- **Declaration specs (`insertion == nil`)**: rewrites `init[?|!]` → `static func <name>`, appends `<resultName>: Self` / `Self?` for `ensures`, sets `translator.selfParam = nil` so `self` cannot be referenced in `requires`/`ensures`.
- **Body specs & ghosts (`insertion != nil`)**: rewrites `init[?|!]` → `mutating func <name>` (returning `Self?` + trailing `return self` for `init?`), and uses `SelfInitFinder` (`790-801`) to rewrite `self.init(...)` → `self = Self(...)` (or optional-unwrapping `guard let` for `init?`).

---

## 3. Concrete Current Bugs & Fragile Edges

Auditing the six paths exposed **six concrete latent defects** worth fixing alongside any refactor:

1. **Reading a defaulted or previously assigned field before all fields are initialized (`self.b = self.a + 1` or `b = a + 1`):**
   - In the fast-path leading assignment loop (`resolve.swift:807-830`), neither `initFieldLocals` nor `receiverID` is bound yet, so `b = a + 1` and `self.b = self.a + 1` emit `.project(self, a)` on an **undeclared** Dafny `self` variable.
   - Even inside the `missingFields` fallback (`resolve.swift:845-874`), **`nominalMemberAccess` (`expressions.swift:674-680`) never checks `initFieldLocals`** — so `self.a` reads (including `//@ assert self.a == ...`) still project from undeclared `self`, whereas bare `a` reads work (`expressions.swift:312-314`).
2. **Early bare `return` inside `missingFields`:**
   - `statements.swift:220-225` emits `.returned(selfParam.id)` (or `Some(selfParam.id)`), but inside `missingFields` `receiverID` isn't constructed until `resolve.swift:871` *after* all remaining statements — so an early bare `return` inside a branch returns an undeclared Dafny variable!
3. **Post-initialization `self` usage inside `missingFields`:**
   - Because `missingFields` only constructs `receiverID` at the very end of the initializer body (`resolve.swift:871`), calling `self.helper()`, reading a computed property on `self`, or writing `//@ assert self.isValid` after a branching `if flag { x = 1 } else { x = 2 }` fails even though `self` is completely initialized at that point.
4. **Implicitly unwrapped `init!` call sites:**
   - `resolve.swift:688` sets `isFailable = syntax.optionalMark != nil` (treating `init!` as `.optional(selfType)`), but `implicitUnwraps` (`resolve.swift:184-188`) only checks `sig.raw?.syntax`, not `rawInitializer` — so calling a verified `init!` in a non-optional context fails instead of unwrapping.
5. **`SelfInitFinder` scope bug (`resolve-specs.swift:790-801`):**
   - Unlike `StructInitKindDetector` (`resolve.swift:890-894`), `SelfInitFinder` does not skip nested closures, functions, or local structs/enums.
6. **`//@ pure` initializers with loops silently emit bodyless `_pure`:**
   - `dafny.swift:1350` calls `try? derivedLogicalBody(...)`; when a `//@ pure init` contains a loop or `do/catch`, it silently falls back to emitting a bodyless `<name>_pure` function slot with no CLI guidance.

---

## 4. Design Alternatives for Unifying Initializer Lowering

### Alternative 1: Patch the Six Existing Paths Incrementally
Fix each concrete defect in place (`nominalMemberAccess` checking `initFieldLocals`, early `return` constructing from `fieldLocals`, `SelfInitFinder` skipping nested scopes, adding `guard let` to the prelude loop, allowing `self.init` in `enum` inits).

- **Pros:** Minimal diff; preserves existing Dafny output on all verified case studies.
- **Cons:** Keeps 6 distinct lowering paths with subtle overlap (e.g. `missingFields` vs fast path vs `wholeSelfInit` vs `Data` init); adding `init(...) throws` (`EN-13`) requires threading error handling into all 6 paths separately.

### Alternative 2: Unified Per-Field Definite-Initialization Lowering (Recommended)
Replace the 4 struct paths (`wholeSelfInit`, prelude loop, top-level-only `lowerDelegatingSelfInit`, and fast/fallback `lowerStoredFieldInit`) with **one uniform struct initializer lowerer**:

1. **Determine delegation up front** (`isDelegating = initKind.callsSelfInit`, validated by `swiftc`'s own definite-initialization checker — Swift guarantees a struct `init` is either delegating on all non-nil/non-throwing paths or non-delegating on all paths).
2. **Pre-body phase:**
   - If **non-delegating**: allocate one local `#init_field:<field.id>` per stored field in declaration order — bound to the field's default initializer expression if it has one (evaluated once, before the body, preserving `SI-27` and `SI-15`), or `.declare`d if it has no default.
   - If **delegating**: declare `#init_field:<field.id>` uninitialized (no defaults evaluated); `self.init(...)` anywhere in `expressionStatement` (matching `dataSelfInitStatements`!) assigns the delegated result's fields into `#init_field:*` (or returns `None` / propagates `Err` on failable/throwing delegation).
3. **Uniform body lowering:**
   - Lower the *entire* `body` via standard `blockStatements`! No prelude whitelist needed — `guard let`, `if`, `switch`, loops, and branching `self.init(...)` all work automatically!
   - Field reads (`a` and `self.a`) read `#init_field:a`.
   - Field writes (`a = rhs` and `self.a = rhs`) write `#init_field:a`.
   - Whole-`self` writes (`self = expr`) bind a temporary `t := expr` and unpack `t.f` into every `#init_field:f`!
   - Any whole-`self` read (`self`, `self.method()`, `self.computedProp`, `return`, end-of-body) synthesizes `.construct(ctor, fieldLocals)` on demand (safe because `swiftc -typecheck` already proved definite initialization at every read/return point!).
4. **Adding `init(...) throws` (`EN-13`) becomes trivial:**
   - A throwing initializer simply sets `resultType` to `.result(selfType, errType)` (or `.result(.optional(selfType), errType)` for `init? throws`) and lets `statements.swift`'s existing `throw` / `try` / `do/catch` machinery handle everything uniformly across all structs, enums, and `Data`!

**Trade-offs:**
- (+) Collapses 4 fragile struct paths (~300 LOC of special cases) into 1 simple, compiler-backed phase model.
- (+) Fixes bugs #1, #2, #3, branching `self.init`, `guard let` before `self.init`, statements after failable `self.init?`, and multi-field `self = ...` + `self.x = ...` all at once!
- (+) Makes `init(...) throws` (`EN-13`, needed by `swift-asn1` / `swift-certificates`) a small, clean addition.
- (-) Emits slightly different local names (`#init_field:*`) in `.dfy.gen` for existing verified initializers (one-time proof-manifest refresh on case studies with verified `init`s); needs a quick check that `derivedLogicalBody` for `//@ pure init` still derives cleanly from the per-field locals (it already handles `.declare`/`.bind`/`.assign`/`.construct`!).

### Alternative 3: Dafny `Option` / Partially-Initialized Struct State
Model `self` as a single Dafny record of optional fields during initialization and unwrap at return.
- **Pros:** Single variable `self`.
- **Cons:** Clutters every field read/write with `Some`/`None` checks that Dafny must re-prove even though `swiftc` already proved definite initialization — strictly worse than Alternative 2's definite-init locals (which Dafny checks natively with zero `Option` overhead).

---

## 5. Open Questions

1. Should we fix the small concrete bugs (#1 `self.a` in `initFieldLocals`, #2 early bare `return`, #4 `init!`, #5 `SelfInitFinder`) immediately before attempting the full Alternative 2 unification, or go straight to Alternative 2 when implementing `init(...) throws` (`EN-13`)?
2. For `didSet`/`willSet` (`EN-13`), Swift skips property observers during `init` (except after `self` is fully initialized / via helper methods) — under Alternative 2, skipping observers on `#init_field:*` writes inside `init` naturally matches Swift's rule. Should `init` observers stay rejected until `didSet` is designed?
3. For `//@ extern` initializers that are *not* `Error` types (e.g. an external value constructor `//@ extern init(rawBytes: Data)` returning `Self` rather than `.anyError`), should `initializerSignature` distinguish `Error`-conforming owners from non-`Error` owners?
