# Design: Verified Initializers, Definite Initialization, and Evaluation Order

> **Status:** Implemented (Alternative 2 `StructInitContext` shipped; `init(...) throws` remains open under `EN-13`)  
> **Related Issues:** [`SI-15`, `SI-27`, `EN-01`](ISSUES.md#8-selected-resolved-soundness-issues) *(resolved)*, [`EN-13`](ISSUES.md#en-13-throwing-initializers-custom-subscripts-property-observers-and-higher-order-closures) *(open: throwing `init`)*  
> **Related Docs:** [DESIGN_THROWS.md](DESIGN_THROWS.md), [DESIGN_VALUE_SEMANTICS.md](DESIGN_VALUE_SEMANTICS.md), [DESIGN_EXTERN.md](DESIGN_EXTERN.md)  
> **Implementation:** [`tools/src/Frontend/extract.swift`](../tools/src/Frontend/extract.swift), [`tools/src/Frontend/resolve.swift`](../tools/src/Frontend/resolve.swift), [`tools/src/Frontend/expressions.swift`](../tools/src/Frontend/expressions.swift), [`tools/src/Frontend/statements.swift`](../tools/src/Frontend/statements.swift), [`tools/src/Compiler/resolve-specs.swift`](../tools/src/Compiler/resolve-specs.swift), [`tools/src/Frontend/nominals.swift`](../tools/src/Frontend/nominals.swift)

> [!IMPORTANT]
> **Current Shipped Design vs. History:**
> - **Shipped today (Alternative 2 — `StructInitContext`):** [`lowerInitializerBody`](../tools/src/Frontend/resolve.swift#L688-L746) uses unified per-field definite-initialization lowering across **3 paths** (`Foundation.Data`, `enum` with `self.init`, and unified `struct`), resolving all 6 earlier initializer defects (§3).
> - **Still open (`EN-13`):** `init(...) throws` / `throws(E)`, `didSet`/`willSet` observers, non-`Error` `//@ extern` initializers, and initializer attribute/modifier allowlist validation (§5).
> - **Preserved history below:** §2.4 preserves the earlier 6-path lowering table, §3 preserves the 6 original defect analyses alongside their fixes, and §4 preserves all three design alternatives evaluated before shipping Alternative 2.

---

## 1. Purpose

Swift initializers have uniquely tricky semantics compared to ordinary functions:
- **Two-phase definite initialization:** stored properties become readable one-by-one before `self` as a whole exists.
- **Stored-property default initializers:** evaluated by Swift *once, in declaration order, before entering a non-delegating initializer body* — even if an early `return nil` fires in a failable initializer (`SI-27`) or a later assignment overwrites the field (`SI-15`) — whereas delegating initializers (`self.init(...)`) leave default evaluation to the delegated-to designated initializer.
- **Multiple syntactic forms:** whole-`self` assignment (`self = ...`), direct stored-field assignments (`self.x = ...` / `x = ...`), branching field assignments (`if cond { x = 1 } else { x = 2 }`), delegating `self.init(...)`, failable `init?` / `init!`, and `extension Foundation.Data` initializers.
- **Future requirements (`EN-13`):** throwing initializers (`init(...) throws`, ubiquitous in `swift-asn1` / `swift-certificates`) and `didSet`/`willSet` observers (which Swift skips during `init`).

[`lowerInitializerBody`](../tools/src/Frontend/resolve.swift#L688-L746) implements **unified per-field definite-initialization lowering** (`StructInitContext`, Alternative 2 below), collapsing the earlier 6-path struct dispatch into 3 clean paths (`Foundation.Data`, `enum`, and unified `struct`).

---

## 2. Current Implementation (`tools/src/`)

### 2.1 Extraction & Signature Resolution
- **Extraction (`extract.swift:168-194`)**:
  - Selects `InitializerDeclSyntax` carrying `//@ verify` (on `struct`, `enum`, or `extension`, including `extension Foundation.Data`) or `//@ extern` (also allowed on `class` for error types).
  - Rejects `async` and `throws`, init-level generics/where clauses, and parameter attributes/modifiers/variadics on non-extern inits.
  - *Remaining minor gap*: unlike `validateDeclaration` for functions, initializer attributes and access modifiers are not currently allowlist-checked.
- **Signatures (`resolve.swift:580-645`)**:
  - `//@ extern` inits: modeled as non-failable error constructors returning `.anyError` (see [DESIGN_EXTERN.md](DESIGN_EXTERN.md)).
  - Verified inits: reject opaque owners, lower `init?` and `init!` as `isFailable = true` / `.optional(selfType)` (with `init!` registered in `implicitUnwraps` at `resolve.swift:186-195` so call sites unwrap cleanly), and synthesize `receiverID = "self#\(initSym.usr)"` with `isStatic: true, isMutating: false, allowOld: false`.
- **Unverified memberwise / authored construction (`nominals.swift:812-890`)**:
  - Rejects `willSet`/`didSet`, property wrappers/`lazy`, and unverified memberwise construction of structs with stored-property default initializers.
  - Authored unverified inits are admitted only if `body.statements.count == fields.count` and every statement is a 1-to-1 `self.field = param` bijection (supporting reordered parameters via `fieldOrder`).

### 2.2 The Three Current Lowering Paths (`resolve.swift:654-746`)

| Path | Trigger | How `self` & Defaults Work |
| --- | --- | --- |
| **1. `Foundation.Data` init** (`resolve.swift:654-664`) | `selfType == .data` | `.declare(receiverID, .data)`; hooks `dataSelfInitStatements` into `expressionStatement` (supports branching `self.init` and statements after failable `self.init?`). |
| **2. `enum` init** (`resolve.swift:703-711`) | `shape.declaration.kind == .enumeration` | `.declare(receiverID, selfType)`; `self = .case(...)` writes `receiverID`, and `enumSelfInitStatements` (`statements.swift:336-371`) supports delegating `self.init(...)` and `self.init(rawValue:)`. |
| **3. Unified `struct` init (`StructInitContext`)** (`resolve.swift:712-745`, `expressions.swift:33-52`, `statements.swift:262-334`) | Any modeled `struct` | Uniform per-field definite-initialization lowering (Alternative 2): allocates `#init_field:<field.id>` locals (evaluating stored defaults once in declaration order up front iff non-delegating); lowers the full body uniformly (`guard let`, branching `self.init(...)`, `self.a` reads, early `return`, `self = expr` unpacking, post-init `self.method()` / `self.computedProp` via `ctx.constructedSelf()`). |

### 2.3 Specification Helper Cloning (`resolve-specs.swift:823-912`)
- **Declaration specs (`insertion == nil`)**: rewrites `init[?|!]` → `static func <name>`, appends `<resultName>: Self` / `Self?` for `ensures`, sets `translator.selfParam = nil` so `self` cannot be referenced in `requires`/`ensures`.
- **Body specs & ghosts (`insertion != nil`)**: rewrites `init[?|!]` → `mutating func <name>` (returning `Self?` + trailing `return self` for `init?`), and uses `SelfInitFinder` (`resolve-specs.swift:896-904`, skipping nested scopes) to rewrite `self.init(...)` → `self = Self(...)` (or optional-unwrapping `guard let` for `init?`).

### 2.4 Evolution: The Pre-Unification Six-Path Architecture *(Historical — Superseded by Alternative 2)*

Initializer support originally grew incrementally across case studies into **six separate lowering paths** inside `lowerInitializerBody` before being unified into the three paths above. Preserved here to record what `StructInitContext` replaced and why:

| Historical Path | Trigger | How `self` & Defaults Worked | Limitations That Motivated Unification |
| --- | --- | --- | --- |
| **1. `Foundation.Data` init** | `selfType == .data` | `.declare(receiverID, .data)`; hooked `dataSelfInitStatements` into `expressionStatement` | Supported branching `self.init` and statements after failable `self.init?` — strictly more flexible than structs |
| **2. `enum` init** | `shape.declaration.kind == .enumeration` | `.declare(receiverID, selfType)`; `self = .case(...)` wrote `receiverID` | Did **not** handle delegating `self.init(...)` inside enum inits |
| **3. Struct `wholeSelfInit`** | `assignsWholeSelf && !callsSelfInit && (!assignsStoredField \|\| fields.count == 1)` | Evaluated & `.discard`ed defaults before body; `.declare(receiverID)`; rewrote single-field `self.only = v` to `.assign(self, ctor(v))` (`EN-01`) | Multi-field structs mixing `self = ...` and `self.x = ...` failed the guard and fell into stored-field lowering |
| **4. Struct prelude + defaults** | Non-whole-`self` struct init | Evaluated all stored defaults **once** in declaration order into `#init_default:<field>` *before* lowering prelude (`SI-27`); prelude accepted `let`/`var`, bool-only `guard`, bare calls, and pure `if`/`switch` | Excluded `guard let` / `guard case` from prelude; if `guard let` preceded `self.init(...)`, delegation failed |
| **5. Struct delegating `self.init`** | `isSelfInitCall` immediately after prelude | Delegated to verified `init` or memberwise ctor; skipped default evaluation (callee ran defaults) | Had to be a single top-level statement after prelude; no statements allowed after failable `self.init?`; ignored parameter default values |
| **6. Struct stored-field init** | Non-delegating struct init | **Fast path**: leading `field = rhs` / `self.field = rhs` + `defaultValues` -> `.construct(ctor, fieldExprs)` then remaining statements.<br>**`missingFields` fallback**: allocated `#init_field:<id>` locals, lowered remaining statements with `initFieldLocals`, constructed `receiverID` at end | Caused the six concrete defects cataloged in §3 |

---

## 3. Historical Defects Resolved by Alternative 2

Auditing the six earlier paths exposed **six concrete latent defects** — all six are now fixed on `main`:

1. ~~**Reading a defaulted or previously assigned field before all fields are initialized (`self.b = self.a + 1` or `b = a + 1`):**~~
   - *Historical cause:* In the fast-path leading assignment loop, neither `initFieldLocals` nor `receiverID` was bound yet, so `b = a + 1` and `self.b = self.a + 1` emitted `.project(self, a)` on an **undeclared** Dafny `self` variable. Even inside the `missingFields` fallback, `nominalMemberAccess` never checked `initFieldLocals`, so `self.a` reads projected from undeclared `self` whereas bare `a` reads worked.
   - **Resolved:** Fixed via `StructInitContext` (`expressions.swift:318-320, 593-599`).
2. ~~**Early bare `return` inside `missingFields`:**~~
   - *Historical cause:* `statements.swift` emitted `.returned(selfParam.id)` (or `Some(selfParam.id)`), but inside `missingFields` `receiverID` wasn't constructed until *after* all remaining statements — so an early bare `return` inside a branch returned an undeclared Dafny variable.
   - **Resolved:** Fixed via `ctx.constructedSelf()` (`statements.swift:235-237`).
3. ~~**Post-initialization `self` usage inside `missingFields`:**~~
   - *Historical cause:* Because `missingFields` only constructed `receiverID` at the very end of the initializer body, calling `self.helper()`, reading a computed property on `self`, or writing `//@ assert self.isValid` after a branching `if flag { x = 1 } else { x = 2 }` failed even though `self` was completely initialized at that point.
   - **Resolved:** Fixed via on-demand `ctx.constructedSelf()` / `ctx.unpack(...)` (`expressions.swift:290-292`, `statements.swift:1205-1207, 1351-1365`).
4. ~~**Implicitly unwrapped `init!` call sites:**~~
   - *Historical cause:* `isFailable = syntax.optionalMark != nil` treated `init!` as `.optional(selfType)`, but `implicitUnwraps` only checked `sig.raw?.syntax`, not `rawInitializer` — so calling a verified `init!` in a non-optional context failed instead of unwrapping.
   - **Resolved:** Fixed at `resolve.swift:186-195` and `expressions.swift:1373-1384`.
5. ~~**`SelfInitFinder` scope bug:**~~
   - *Historical cause:* Unlike `StructInitKindDetector`, `SelfInitFinder` did not skip nested closures, functions, or local structs/enums.
   - **Resolved:** Fixed at `resolve-specs.swift:896-904`.
6. ~~**`//@ pure` initializers swallowing `derivedLogicalBody` errors via `try?`:**~~
   - *Historical cause:* `dafny.swift` called `try? derivedLogicalBody(...)`; any `TranslationError` or unsupported loop/do-catch silently fell back to emitting a bodyless `<name>_pure` function slot with no CLI guidance.
   - **Resolved:** `dafny.swift:1459` now uses `try derivedLogicalBody(...)` so real `TranslationError`s propagate directly (loops/do-catch in `//@ pure init` still emit a bodyless `_pure` slot at `dafny.swift:1488-1491`).

---

## 4. Design Alternatives for Unifying Initializer Lowering

### Alternative 1: Patch the Six Existing Paths Incrementally *(Not Chosen)*
Fix each concrete defect in place (`nominalMemberAccess` checking `initFieldLocals`, early `return` constructing from `fieldLocals`, `SelfInitFinder` skipping nested scopes, adding `guard let` to the prelude loop, allowing `self.init` in `enum` inits).

- **Pros:** Minimal diff; preserves existing Dafny output on all verified case studies.
- **Cons:** Keeps 6 distinct lowering paths with subtle overlap (e.g. `missingFields` vs fast path vs `wholeSelfInit` vs `Data` init); adding `init(...) throws` (`EN-13`) requires threading error handling into all 6 paths separately.

### Alternative 2: Unified Per-Field Definite-Initialization Lowering *(Chosen & Shipped)*
Replace the 4 struct paths (`wholeSelfInit`, prelude loop, top-level-only `lowerDelegatingSelfInit`, and fast/fallback `lowerStoredFieldInit`) with **one uniform struct initializer lowerer** (`StructInitContext`):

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
4. **Adding `init(...) throws` (`EN-13`) becomes straightforward:**
   - A throwing initializer simply sets `resultType` to `.result(selfType, errType)` (or `.result(.optional(selfType), errType)` for `init? throws`) and lets `statements.swift`'s existing `throw` / `try` / `do/catch` machinery handle everything uniformly across all structs, enums, and `Data`!

**Trade-offs:**
- (+) Collapses 4 fragile struct paths (~300 LOC of special cases) into 1 simple, compiler-backed phase model.
- (+) Fixes bugs #1, #2, #3, branching `self.init`, `guard let` before `self.init`, statements after failable `self.init?`, and multi-field `self = ...` + `self.x = ...` all at once!
- (+) Makes `init(...) throws` (`EN-13`, needed by `swift-asn1` / `swift-certificates`) a small, clean addition.
- (-) Emitted slightly different local names (`#init_field:*`) in `.dfy.gen` (one-time proof-manifest refresh); `derivedLogicalBody` for `//@ pure init` works directly over `.declare`/`.bind`/`.assign`/`.construct`.

### Alternative 3: Dafny `Option` / Partially-Initialized Struct State *(Not Chosen)*
Model `self` as a single Dafny record of optional fields during initialization and unwrap at return.
- **Pros:** Single variable `self`.
- **Cons:** Clutters every field read/write with `Some`/`None` checks that Dafny must re-prove even though `swiftc` already proved definite initialization — strictly worse than Alternative 2's definite-init locals (which Dafny checks natively with zero `Option` overhead).

---

## 5. Open Questions & Remaining Work (`EN-13`)

1. **Alternative 2 unification *(Settled — Shipped)*:** Went straight to Alternative 2 (`StructInitContext`) alongside fixing bugs #1–#6; `init(...) throws` / `throws(E)` (`EN-13`) remains open atop this unified path.
2. **Property observers (`didSet`/`willSet`, `EN-13`) *(Open)*:** Swift skips property observers during `init` (except after `self` is fully initialized / via helper methods) — under Alternative 2, skipping observers on `#init_field:*` writes inside `init` naturally matches Swift's rule. Should `init` observers stay rejected until `didSet` is designed?
3. **Non-`Error` `//@ extern` initializers *(Open)*:** For `//@ extern` initializers that are *not* `Error` types (e.g. an external value constructor `//@ extern init(rawBytes: Data)` returning `Self` rather than `.anyError`), should `initializerSignature` distinguish `Error`-conforming owners from non-`Error` owners?
4. **Initializer attribute/modifier allowlist *(Open)*:** Add allowlist validation in `extract.swift:168-194` matching `validateDeclaration` for functions.
