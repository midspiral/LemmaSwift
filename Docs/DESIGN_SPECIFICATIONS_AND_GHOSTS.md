# Design: Specification Dialect, Helper Cloning, Ghosts, and `//@ pure` Synthesis (`SI-18`)

> **Status:** Implemented (`SI-18`, Option G1 ghosts, combined body cloning, and `try derivedLogicalBody` shipped; Options P1/L1 remain open design questions)  
> **Related Issues:** [`SI-18`](ISSUES.md#8-selected-resolved-soundness-issues) *(resolved)*  
> **Related Docs:** [ANNOTATIONS.md](ANNOTATIONS.md), [DESIGN_ARCHITECTURE.md](DESIGN_ARCHITECTURE.md), [DESIGN_INITIALIZERS.md](DESIGN_INITIALIZERS.md)  
> **Implementation:** [`tools/src/Compiler/spec.swift`](../tools/src/Compiler/spec.swift), [`tools/src/Compiler/annotations.swift`](../tools/src/Compiler/annotations.swift), [`tools/src/Compiler/resolve-specs.swift`](../tools/src/Compiler/resolve-specs.swift), [`tools/src/Frontend/statements.swift`](../tools/src/Frontend/statements.swift), [`tools/src/Core/dafny.swift`](../tools/src/Core/dafny.swift)

> [!IMPORTANT]
> **Current Shipped Design vs. History:**
> - **Shipped today:** `SI-18` (#1 legacy `undefined`/`===` rewrites removed; #2 nested local `func` declaration annotations rejected fail-closed), local-function body-assert USR remapping (`extract.swift:491-494`), **Option G1** offset-keyed ghost IDs + combined body cloning (`resolve-specs.swift:455-512, 1126`), and `try derivedLogicalBody(...)` error propagation (`dafny.swift:1459`).
> - **Still open:** `//@ pure` design choices **Options P1 vs. P2** (`ensures` placement on transparent `//@ pure`) and **Options L1 vs. L2** (explicit diagnostic vs. implicit `_pure` loop fallback), plus logical-body skipping of `//@ assume`/`//@ ghost` (§3.2, §4.3).
> - **Preserved history below:** §3.1 retains the full original `SI-18` and ghost/pure defect analyses alongside their fixes; §4 retains all evaluated options (including G1 *Shipped* vs. G2 *Not Chosen*).

---

## 1. Purpose

One of LemmaSwift's core architectural strengths is that **all specifications are typechecked by the real Swift compiler (`swiftc -typecheck`) and resolved by SourceKit** — never by a hand-rolled name binder. Achieving that in comments-only Swift requires a sophisticated multi-stage pipeline across `spec.swift`, `annotations.swift`, `resolve-specs.swift` (~1,200 LOC), and `dafny.swift`:

1. Parsing `//@` comment annotations and attaching them to declarations, statements, block trailing braces, and loops (`annotations.swift`).
2. Rewriting LemmaSwift's specification dialect (`\result`, `\old`, `\index`, `==>`, `<==>`, `forall`, `exists`, `perm`) into valid Swift expressions (`spec.swift`).
3. Synthesizing cloned helper functions inside a temporary Swift file (`SpecificationSource` in `resolve-specs.swift`), injecting preceding `//@ ghost` declarations, exposing private nested owners, qualifying ancestor nested types, and remapping SourceKit USRs back to the original AST (`ProofContext`).
4. Lowering `//@ pure` Swift functions into Dafny `function ... by method { ... }` (or `_pure` slots + `_ensures` lemmas) in `dafny.swift`.

Because this pipeline is dense and undocumented as a design spec, subtle corner cases (`SI-18`, local function annotations, ghost lexical ordering, and `//@ pure` loop fallbacks) are easy to miss. This document records the exact current mechanics, catalogs all remaining edge cases, and proposes clean fixes.

---

## 2. End-to-End Pipeline Audit (`tools/src/`)

### 2.1 Annotation Scanning & Attachment (`annotations.swift`)
- `SourceAnnotations.init` (`L27-49`): extracts every `//@` line comment from token trivia (requiring own-line placement, `L35-41`), runs `AnnotationScanner` (`L163-332`), and fails closed on any unconsumed annotation (`orphan specification`, `L45-48`).
- `attached(to:)` (`L64-87`): walks leading trivia in reverse, stopping at blank lines (>1 newline) or non-`//@` comments.
- Attachment points:
  - **Declarations** (`declarations[nodeOffset]`): `FunctionDeclSyntax` (`L175-193`), `InitializerDeclSyntax` (`L226-240`), computed/static `VariableDeclSyntax` (`L242-274`), `AccessorDeclSyntax` (`L276-290`), types/extensions (`L220-224, 292-308`). Consumes `declarationKinds` from both leading trivia and `bodyPrefix(body)`.
  - **Statements** (`statements[itemOffset]`): `CodeBlockItemSyntax` inside `CodeBlockSyntax`, `AccessorBlockSyntax`, or `SwitchCaseSyntax` (`L203-210`); consumes `assert`, `assume`, `ghost`.
  - **Block trailing** (`blockTrailing[rightBraceOffset]`): `CodeBlockSyntax.rightBrace` (`L195-201`); consumes `assert`, `assume`, `ghost`.
  - **Loops** (`loops[loopOffset]`): `WhileStmtSyntax` and `ForStmtSyntax` (`L212-219, 310-321`); consumes `invariant` and `decreases` (forbids `decreases` on `for`).

### 2.2 Dialect Rewriting (`spec.swift`)
`parseSpecification(_:resultName:helperPrefix:)` (`L45-74`):
1. `SpecificationTokens` (`L107-139`): rewrites `\result` → `<resultName>`, `\old` → `<prefix>_old`, `\index` → `<prefix>_index` (legacy `===`/`!==` rewrites were removed in `SI-18`).
2. Custom `OperatorTable`: folds `==>` (right-assoc) and `<==>` (right-assoc) above `FunctionArrowPrecedence`.
3. `SpecificationValidation`: rejects unknown `\foo` (`KeyPathExprSyntax`), regex literals, assignments, interpolated string literals, and closures outside the modeled collection-closure methods.
4. `SpecificationRewriter` (`L143-195`):
   - `a ==> b` → `(!(a)) || (b)`; `a <==> b` → `(!(!(a))) == (!(!(b)))`. (Legacy `undefined` → `nil` rewrite was removed in `SI-18`.)
   - `perm(a, b)` → `<prefix>_perm(a, b)`.
   - `forall(x: int|nat, body)` / `exists(...)` → `<prefix>_(forall|exists)_(int|nat)({ (x: Swift.Int) -> Swift.Bool in return <body> })`.

### 2.3 Helper Synthesis & USR Remapping (`resolve-specs.swift`)
- **In-place private owner exposure (`exposePrivateNestedOwners`):** overwrites the 7 UTF-8 bytes of `private` on nested enclosing types with 7 ASCII spaces so appended `extension Outer.Inner { ... }` helpers typecheck while keeping every source byte offset identical!
- **`NestedTypeScopeTable` (`L12-165`):** qualifies unqualified ancestor nested type references (`Inner` → `Outer.Inner`) inside appended extension helpers.
- **`EditedSource` (`L1173-1190`):** applies UTF-8 byte edits in reverse order and exposes `translatedOffset(_:)` to map any original local/parameter byte offset to its exact offset inside the cloned helper.
- **Helper forms:**
  - *Declaration clauses (`insertion == nil`)*: synthesize `func <name>(..., <resultName>: <ResultType>) -> Swift.Bool|Int { return <expr> }` (stripping `mutating`, `throws`, `@inlinable`; rewriting `init` → `static func`; binding `let <resultName>: <PropType> = self.<prop>` for non-throwing properties).
  - *Body clauses (`insertion != nil`, functions/properties/initializers)*: `cloneCombinedBody` / `combinedBodyInsertionEdits` (`L455-512, 691-703, 747-758`) clones the body once per declaration, inserting all `//@ ghost` declarations and `let <marker>: <Swift.Bool|Int> = <expr>; _ = <marker>` checks at their exact lexical offsets (`ProofSites`).
- **`ProofContext` USR remapping (`L975-1155`):**
  - Walks the original declaration with `LocalSyntaxCollector` (`extract.swift:484-505`, including nested `FunctionDeclSyntax` parameters/bodies), translates each identifier's offset via `helper.start + helper.edited.translatedOffset(sourceOffset - sourceStart)`, queries SourceKit at both offsets, and binds `translator.aliases[cloned.usr] = original.usr`!
  - Remaps injected ghosts by declaration offset (`L1126`), binding `cloned.usr` → `"ghost#\(owner)#\(ghost.offset)"` (Option G1 — preventing collisions between same-named ghosts in disjoint branches).
  - For `ensures`, aliases the synthesized result parameter/binding to `"result"`.

### 2.4 `//@ pure` Synthesis (`dafny.swift:949-1340, 1426-1495`)
- `derivedLogicalBody` symbolically lowers loop-free pure statement lists into a single Dafny expression (inlining single-use/atomic locals, emitting `var b := rhs; tail` for multi-use locals, CPS-lowering `tryPropagate` via `lowerPureExpression`, and updating nested structs via `functionalPathUpdate`).
- Emits `function F(...) { <logical> } by method { <DafnyLowering> }`.
- **Contract placement difference (`L1462-1488`):**
  - `//@ pure //@ opaque`: attaches `ensures` directly on `function {:opaque} F(...)` and puts `reveal F();` at top of `by method`.
  - Default transparent `//@ pure`: omits `ensures` from `function F(...)` and emits a separate `lemma F_ensures(...)` with `{}` body.
- **Fallback slot (`L1459-1491`):** calls `try derivedLogicalBody(...)` (propagating real `TranslationError`s directly instead of swallowing them); when `derivedLogicalBody` returns `nil` (loops, `mutating` calls, `do`/`catch`), emits `function F(...) { F_pure(...) } by method { ... }` plus a **bodyless** `function F_pure(...)` requiring manual completion in `.dfy`.

---

## 3. Audit Status: Historical Resolved Bugs & Remaining Sharp Edges

### 3.1 Historical Bugs Resolved in `SI-18` & Follow-Ups

1. ~~**`SI-18 #1` — Unconditional `undefined` → `nil` and `===`/`!==` → `==`/`!=`:**~~
   - *Historical cause:* Legacy carryover from LemmaScript (JavaScript) in `spec.swift`. A Swift parameter or local legitimately named `undefined` was silently rewritten to `nil` in every specification, and `===`/`!==` (Swift reference-identity operators) were silently rewritten to value equality `==`/`!=`.
   - **Resolved:** Deleted from `spec.swift:107-195`; regression-tested in `test-soundness.sh` `54a–54f`.
2. ~~**`SI-18 #2` — Nested local `func` declaration annotations silently swallowed:**~~
   - *Historical cause:* `AnnotationScanner.visit(FunctionDeclSyntax)` consumed `requires`, `ensures`, `decreases`, `verify`, `pure`, `type` on nested local functions (suppressing the orphan check), while `ProofSites` and `registerLocalFunction` ignored `annotations.declaration(localFn)` completely.
   - **Resolved:** Rejected fail-closed via `isNestedLocalFunction` in `annotations.swift:175-187, 214-217`.
3. ~~**Local-function body-assert remapping bug:**~~
   - *Historical cause:* `ProofSites` walked *into* nested local function bodies (collecting body/trailing `//@ assert` clauses), **but** `LocalSyntaxCollector` skipped nested `FunctionDeclSyntax` (`.skipChildren`) — so an `//@ assert` inside a nested local `func` referencing a local-function parameter or local had no USR alias in `ProofContext` and failed to resolve.
   - **Resolved:** `LocalSyntaxCollector` now collects nested `FunctionDeclSyntax` parameters and visits children (`extract.swift:491-494`).
4. ~~**Ghost preceding-clause filtering & name-keyed collisions:**~~
   - *Historical cause:* Earlier `renderPrecedingGhosts` filtered `ghosts.filter { $0.offset < annotation.offset }` and `ProofContext` keyed ghost IDs only by `"ghost#\(owner)#\(name)"`, risking name collisions between two same-named ghosts in disjoint `if`/`else` or `switch` arms.
   - **Resolved (Option G1):** `ProofContext` now keys ghosts by declaration offset `"ghost#\(owner)#\(ghost.offset)"` (`resolve-specs.swift:1126`, verified in `test-soundness.sh:3745-3759`), and `cloneCombinedBody` replaced per-clause `renderPrecedingGhosts`.
5. ~~**`//@ pure` silently swallowing `derivedLogicalBody` errors:**~~
   - *Historical cause:* `try? derivedLogicalBody(...)` converted any `TranslationError` (not just unsupported loops/do-catch) into a bodyless `F_pure(...)` declaration with no CLI error explaining why Dafny failed.
   - **Resolved:** `dafny.swift:1459` now uses `try derivedLogicalBody(...)` (verified by `en25-pure-reports-nonpure-error`).

### 3.2 Remaining `//@ pure` Sharp Edges *(Still Open)*
1. **`//@ pure` ignores `//@ ghost`/`//@ assert`/`//@ assume` in the logical body (`dafny.swift:1290`):**
   - In `derivedLogicalBody`, `.asserted`, `.assumed`, `.ghostBind`, and `.ghostAssign` are skipped (they run only inside `by method { ... }`). That means a `//@ pure` function using `//@ assume` to prove an `assert` inside its body can pass `by method` while the pure `function` header fails well-formedness (e.g. a division or index check inside the logical expression that depended on the `//@ assume`).
2. **Transparent `//@ pure` omits `ensures` from the `function` header (`dafny.swift:1462`):**
   - Callers of a transparent `//@ pure` function do not automatically receive its `ensures` clauses as postconditions on `function F(...)` (only via the separate `lemma F_ensures(...)` or unfolding `F`'s body; use `//@ opaque` when direct header `ensures` is desired), which surprises users whenever Z3 chooses not to unfold a recursive or large `//@ pure` function.
3. **Loop-containing `//@ pure` functions still emit an implicit bodyless `F_pure` slot** (`dafny.swift:1488-1491`).

---

## 4. Design Alternatives

### 4.1 Closing `SI-18 #1` and `#2` *(Shipped)*
- **Remove `undefined` → `nil` and `===`/`!==` → `==`/`!=` from `spec.swift`** *(Shipped)* — Swift users write `nil`, `==`, `!=`.
- **Reject declaration annotations on nested local `func`s** *(Shipped)* — fail-closed in `AnnotationScanner`, zero silent drops.
- **Fix local-func body `//@ assert` USR remapping** *(Shipped)* — `LocalSyntaxCollector` visits nested `FunctionDeclSyntax` parameters and bodies so `//@ assert x > 0` inside a local `func helper(_ x: Int)` resolves cleanly.

### 4.2 Ghost Variable Identity & Scoping *(Option G1 Shipped)*
- **Option G1 (Scope-keyed ghost IDs — *Chosen & Shipped*):** Key ghost IDs by declaration offset `"ghost#\(owner)#\(ghost.offset)"` instead of `"ghost#\(owner)#\(ghost.name)"`, and match cloned ghost declarations by translated offset (just like ordinary locals) instead of name matching. Eliminates same-name collisions across disjoint `if`/`else` or `switch` arms!
- **Option G2 (Keep name-keyed ghosts, reject duplicate names per function — *Not Chosen*):** Simpler (~5 LOC check in `SpecificationSource`), bans shadowing/redeclaring the same ghost name anywhere in a function.

### 4.3 `//@ pure` Postconditions & Loop Fallbacks *(Still Open)*
- **On `ensures` placement (`dafny.swift:1462`):**
  - **Option P1 (Always attach `ensures` on `function F(...)`):** Every `//@ pure` function gets its `ensures` directly on `function F(...)` (matching `//@ pure //@ opaque` and `//@ extern //@ pure`), and the separate `F_ensures` lemma is no longer needed. Dafny verifies the `ensures` directly on `function F(...)` and callers immediately get the postconditions without unfolding.
  - **Option P2 (Current — Keep companion `F_ensures` lemma):** Useful when a `//@ pure` function's postcondition requires a manual inductive proof in `.dfy` that cannot be stated inside the single-expression `function` body (though since Dafny `function` bodies can contain `assert`/`calc` statements before the return expression, Option P1 still supports authored proof hints via `ProofAdditions`).
- **On `//@ pure` with loops / `derivedLogicalBody == nil`:**
  - **Option L1 (Explicit CLI diagnostic / opt-in slot — Recommended):** Fail closed with a clear diagnostic (`"//@ pure function 'f' contains a loop or statement without a closed-form logical body; remove //@ pure or declare //@ pure(slot) to author 'f_pure' in .dfy"`) instead of silently emitting an unverified bodyless `f_pure` that fails Dafny mysteriously. *(Stopping `try?` swallowing has already shipped at `dafny.swift:1459`.)*
  - **Option L2 (Current — Keep implicit `_pure` slot, emit CLI notice):** Keep current behavior and optionally print a clear message pointing to `F_pure` when verification fails.

---

## 5. Open Questions

1. ~~Should we delete the legacy `undefined` → `nil` and `===`/`!==` rewrites (`SI-18 #1`) outright?~~ *(Settled — Shipped.)*
2. For transparent `//@ pure` functions *(Open)*, should we attach `ensures` directly to `function F(...)` (Option P1) or keep the companion `lemma F_ensures(...)` (Option P2) because some case studies (`Signal-iOS`, `lemmaswift-showcase`) attach inductive proofs to `F_ensures`?
3. For `//@ pure` functions with loops *(Open)*, should we require an explicit opt-in or fail with a clear diagnostic (Option L1) instead of silently emitting a bodyless `F_pure`?
