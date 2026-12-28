# Design: Specification Dialect, Helper Cloning, Ghosts, and `//@ pure` Synthesis (`SI-18`)

> **Status:** Current Architecture & Cleanup Design  
> **Related Issues:** [`SI-18`](ISSUES.md#si-18-specification-dialect-and-nested-local-function-edge-cases)  
> **Related Docs:** [ANNOTATIONS.md](ANNOTATIONS.md), [DESIGN_ARCHITECTURE.md](DESIGN_ARCHITECTURE.md), [DESIGN_INITIALIZERS.md](DESIGN_INITIALIZERS.md)  
> **Implementation:** [`tools/src/Compiler/spec.swift`](../tools/src/Compiler/spec.swift), [`tools/src/Compiler/annotations.swift`](../tools/src/Compiler/annotations.swift), [`tools/src/Compiler/resolve-specs.swift`](../tools/src/Compiler/resolve-specs.swift), [`tools/src/Frontend/statements.swift`](../tools/src/Frontend/statements.swift), [`tools/src/Core/dafny.swift`](../tools/src/Core/dafny.swift)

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
`parseSpecification(_:resultName:helperPrefix:)` (`L43-72`):
1. `SpecificationTokens` (`L101-139`): rewrites `\result` → `<resultName>`, `\old` → `<prefix>_old`, `\index` → `<prefix>_index`, and **`===` → `==` / `!==` → `!=` unconditionally (`L135-136`)**.
2. Custom `OperatorTable` (`L46-63, 87-91`): folds `==>` (right-assoc) and `<==>` (right-assoc) above `FunctionArrowPrecedence`.
3. `SpecificationValidation` (`L212-262`): rejects unknown `\foo` (`KeyPathExprSyntax`), regex literals, assignments, interpolated string literals, and closures outside the 9 modeled collection-closure methods.
4. `SpecificationRewriter` (`L143-210`):
   - `a ==> b` → `(!(a)) || (b)` (`L155`); `a <==> b` → `(!(!(a))) == (!(!(b)))` (`L156-159`).
   - **Unconditionally rewrites any identifier named `undefined` → `nil` (`L164-167`)**.
   - `perm(a, b)` → `<prefix>_perm(a, b)` (`L173-181`).
   - `forall(x: int|nat, body)` / `exists(...)` → `<prefix>_(forall|exists)_(int|nat)({ (x: Swift.Int) -> Swift.Bool in return <body> })` (`L182-199`).

### 2.3 Helper Synthesis & USR Remapping (`resolve-specs.swift`)
- **In-place private owner exposure (`exposePrivateNestedOwners`, `L216, 563-592`):** overwrites the 7 UTF-8 bytes of `private` on nested enclosing types with 7 ASCII spaces so appended `extension Outer.Inner { ... }` helpers typecheck while keeping every source byte offset identical!
- **`NestedTypeScopeTable` (`L12-168`):** qualifies unqualified ancestor nested type references (`Inner` → `Outer.Inner`) inside appended extension helpers.
- **`EditedSource` (`L1119-1141`):** applies UTF-8 byte edits in reverse order and exposes `translatedOffset(_:)` to map any original local/parameter byte offset to its exact offset inside the cloned helper.
- **Helper forms:**
  - *Declaration clauses (`insertion == nil`)*: synthesize `func <name>(..., <resultName>: <ResultType>) -> Swift.Bool|Int { return <expr> }` (stripping `mutating`, `throws`, `@inlinable`; rewriting `init` → `static func`; binding `let <resultName>: <PropType> = self.<prop>` for non-throwing properties).
  - *Body clauses (`insertion != nil`, functions/properties/initializers)*: clone the full body, inject preceding `//@ ghost` declarations (`renderPrecedingGhosts`, `L544-558`) plus `let <marker>: <Swift.Bool|Int> = <expr>; _ = <marker>` at `insertion - start` (`ProofSites`, `L803-856`).
- **`ProofContext` USR remapping (`L860-1101`):**
  - Walks the original declaration with `LocalSyntaxCollector` (`extract.swift:484-505`), translates each identifier's offset via `helper.start + helper.edited.translatedOffset(sourceOffset - sourceStart)`, queries SourceKit at both offsets, and binds `translator.aliases[cloned.usr] = original.usr`!
  - Remaps injected preceding ghosts by scanning the cloned helper outside `originalClonedOffsets` (`L945-958`) and binding `cloned.usr` → `"ghost#\(owner)#\(ident)"`.
  - For `ensures`, aliases the synthesized result parameter/binding to `"result"` (`L959-971`).

### 2.4 `//@ pure` Synthesis (`dafny.swift:858-1232, 1302-1394`)
- `derivedLogicalBody` (`L1071-1193`) symbolically lowers loop-free pure statement lists into a single Dafny expression (inlining single-use/atomic locals, emitting `var b := rhs; tail` for multi-use locals, CPS-lowering `tryPropagate` via `lowerPureExpression` at `L886-996`, and updating nested structs via `functionalPathUpdate` at `L1206-1232`).
- Emits `function F(...) { <logical> } by method { <DafnyLowering> }` (`L1353-1380`).
- **Contract placement difference (`L1355-1357, 1385-1387`):**
  - `//@ pure //@ opaque`: attaches `ensures` directly on `function {:opaque} F(...)` and puts `reveal F();` at top of `by method`.
  - Default transparent `//@ pure`: omits `ensures` from `function F(...)` and emits a separate `lemma F_ensures(...)` with `{}` body.
- **Fallback slot (`L1350-1358, 1381-1384`):** when `derivedLogicalBody` returns `nil` (or throws, silently caught by `try?`!), emits `function F(...) { F_pure(...) } by method { ... }` plus a **bodyless** `function F_pure(...)` requiring manual completion in `.dfy`.

---

## 3. Concrete Bugs & Hairy Edge Cases Found

### 3.1 Open `SI-18` Soundness / Correctness Gaps
1. **`SI-18 #1` — Unconditional `undefined` → `nil` and `===`/`!==` → `==`/`!=` (`spec.swift:135-136, 164-167`):**
   - Legacy carryover from LemmaScript (JavaScript). In Swift, a parameter or local legitimately named `undefined` gets silently rewritten to `nil` in every specification, and `===`/`!==` (Swift reference-identity operators) get silently rewritten to value equality `==`/`!=`!
2. **`SI-18 #2` — Nested local `func` declaration annotations silently swallowed (`annotations.swift:175-193`, `statements.swift:1733-1763`):**
   - `AnnotationScanner.visit(FunctionDeclSyntax)` consumes `requires`, `ensures`, `decreases`, `verify`, `pure`, `type` on nested local functions (so the orphan check never fires!), while `ProofSites` and `registerLocalFunction` ignore `annotations.declaration(localFn)` completely.
3. **Newly discovered local-function body-assert remapping bug (`extract.swift:504`, `resolve-specs.swift:905-915`):**
   - `ProofSites` walks *into* nested local function bodies (collecting body/trailing `//@ assert` clauses), **but** `LocalSyntaxCollector` skips nested `FunctionDeclSyntax` (`override func visit(_ node: FunctionDeclSyntax) -> SyntaxVisitorContinueKind { .skipChildren }` at `extract.swift:504`)!
   - Result: an `//@ assert` inside a nested local `func` that references a parameter or local of that local function has no USR alias in `ProofContext` and fails to resolve!

### 3.2 Ghost & `//@ pure` Sharp Edges
4. **Ghost preceding-clause filtering uses lexical offset, not control-flow dominance (`resolve-specs.swift:290, 366, 455`):**
   - `preceding = ghosts.filter { $0.offset < annotation.offset }`. If a `//@ ghost let g = ...` is declared inside an `if` branch (lines 10–12), a later `//@ assert` on line 20 *after* the `if` gets `g` injected into the cloned helper at line 11 — which works cleanly only because Swift's own scoping in the cloned helper keeps `g` local to the `if` block (so `swiftc` rejects referencing `g` on line 20). However, if two sibling `if`/`else` branches both declare `//@ ghost let g = ...` with different types or if a ghost inside a `return`-ing branch precedes a later annotation, `renderPrecedingGhosts` still injects both into the cloned helper, and `ProofContext` keys ghost IDs only by `"ghost#\(owner)#\(name)"` (`L953`) — risking name collision between two same-named ghosts in disjoint branches!
5. **`//@ pure` silently swallows `derivedLogicalBody` errors (`dafny.swift:1350`):**
   - `try? derivedLogicalBody(...)` converts any `TranslationError` (or unsupported loop/local-func/do-catch) into a bodyless `F_pure(...)` declaration with no CLI message explaining why Dafny failed verification.
6. **`//@ pure` ignores `//@ ghost`/`//@ assert`/`//@ assume` in the logical body (`dafny.swift:1189`):**
   - In `derivedLogicalBody`, `.asserted`, `.assumed`, `.ghostBind`, and `.ghostAssign` are skipped (they run only inside `by method { ... }`). That means a `//@ pure` function using `//@ assume` to prove an `assert` inside its body can pass `by method` while the pure `function` header fails well-formedness (e.g. a division or index check inside the logical expression that depended on the `//@ assume`)!
7. **Transparent `//@ pure` omits `ensures` from the `function` header (`dafny.swift:1355`):**
   - Callers of a transparent `//@ pure` function do not automatically receive its `ensures` clauses as postconditions on `function F(...)` (only via the separate `lemma F_ensures(...)` or unfolding `F`'s body), which surprises users whenever Z3 chooses not to unfold a recursive or large `//@ pure` function.

---

## 4. Design Alternatives

### 4.1 Closing `SI-18 #1` and `#2` (Straightforward — No Trade-off)
- **Remove `undefined` → `nil` and `===`/`!==` → `==`/`!=` from `spec.swift`** (verify zero fixtures rely on JS-style `undefined`/`===` first; Swift users write `nil`, `==`, `!=`).
- **Reject declaration annotations on nested local `func`s** in `registerLocalFunction` (or `AnnotationScanner` when inside a function/init/getter body): throw `"Declaration annotations (//@ requires, //@ ensures, ...) are not supported on nested local functions; place //@ assert inside the body instead"` — fail-closed, zero silent drops.
- **Fix local-func body `//@ assert` USR remapping:** either let `LocalSyntaxCollector` collect local-function parameters/locals when `includeBody == true` (so `//@ assert x > 0` inside a local `func helper(_ x: Int)` actually works!) or explicitly reject body annotations inside local functions.

### 4.2 Ghost Variable Identity & Scoping
- **Option G1 (Scope-keyed ghost IDs — Recommended):** Key ghost IDs by declaration offset `"ghost#\(owner)#\(ghost.offset)"` instead of `"ghost#\(owner)#\(ghost.name)"`, and match cloned ghost declarations by `translatedOffset` (just like ordinary locals!) instead of name matching. Eliminates same-name collisions across disjoint `if`/`else` or `switch` arms!
- **Option G2 (Keep name-keyed ghosts, reject duplicate names per function):** Simpler (~5 LOC check in `SpecificationSource`), bans shadowing/redeclaring the same ghost name anywhere in a function.

### 4.3 `//@ pure` Postconditions & Loop Fallbacks
- **On `ensures` placement (`dafny.swift:1355`):**
  - **Option P1 (Always attach `ensures` on `function F(...)`):** Every `//@ pure` function gets its `ensures` directly on `function F(...)` (matching `//@ pure //@ opaque` and `//@ extern //@ pure`), and the separate `F_ensures` lemma is no longer needed! Dafny verifies the `ensures` directly on `function F(...)` (and callers immediately get the postconditions without unfolding!).
  - **Option P2 (Keep companion `F_ensures` lemma):** Useful only when a `//@ pure` function's postcondition requires a manual inductive proof in `.dfy` that cannot be stated inside the single-expression `function` body (since Dafny `function` bodies can contain `assert`/`calc` statements before the return expression, Option P1 still supports authored proof hints via `ProofAdditions`!).
- **On `//@ pure` with loops / `derivedLogicalBody == nil`:**
  - **Option L1 (Explicit CLI diagnostic / opt-in slot — Recommended):** Fail closed with a clear diagnostic (`"//@ pure function 'f' contains a loop or statement without a closed-form logical body; remove //@ pure or declare //@ pure(slot) to author 'f_pure' in .dfy"`) instead of silently emitting an unverified bodyless `f_pure` that fails Dafny mysteriously. Also stop using `try?` at `dafny.swift:1350` so real `TranslationError`s surface directly.
  - **Option L2 (Keep implicit `_pure` slot, emit CLI notice):** Keep current behavior but print a clear message pointing to `f_pure` when verification fails.

---

## 5. Open Questions

1. Should we delete the legacy `undefined` → `nil` and `===`/`!==` rewrites (`SI-18 #1`) outright (after verifying no test fixtures use them)?
2. For transparent `//@ pure` functions, should we attach `ensures` directly to `function F(...)` (Option P1) or keep the companion `lemma F_ensures(...)` (Option P2) because some case studies (`Signal-iOS`, `lemmaswift-showcase`) attach inductive proofs to `F_ensures`?
3. For `//@ pure` functions with loops, should we require an explicit opt-in or fail with a clear diagnostic (Option L1) instead of silently emitting a bodyless `F_pure`?
