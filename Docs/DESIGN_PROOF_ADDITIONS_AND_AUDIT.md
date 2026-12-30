# Design: Proof-Additions Gate, Staged Verification, and `dafny audit` Reconciliation (`SI-22`, `SI-23`, `SI-35`)

> **Status:** Implemented (`SI-22`, `SI-23`) with Known Structural Gate Bypasses Open ([`SI-35`](ISSUES.md#si-35-proofadditions-structural-gate-bypasses-deferred-design-pass))  
> **Related Issues:** [`SI-35`](ISSUES.md#si-35-proofadditions-structural-gate-bypasses-deferred-design-pass) *(open)*, [`SI-22`](ISSUES.md#8-selected-resolved-soundness-issues), [`SI-23`](ISSUES.md#8-selected-resolved-soundness-issues)  
> **Related Docs:** [SEMANTICS.md §5](SEMANTICS.md#5-proof-integrity--audit-gate-trustproof_additionsswift-trustworkspaceswift), [DESIGN_WORKSPACE_AND_PROOFS.md](DESIGN_WORKSPACE_AND_PROOFS.md), [DESIGN_EXTERN.md](DESIGN_EXTERN.md), [DESIGN_STUB_MODULES.md](DESIGN_STUB_MODULES.md)  
> **Implementation:** [`tools/src/Trust/proof_additions.swift`](../tools/src/Trust/proof_additions.swift), [`tools/src/Trust/workspace.swift`](../tools/src/Trust/workspace.swift)  
> **Tests:** [`tools/test-soundness.sh`](../tools/test-soundness.sh) (sections 33a–33g), [`tools/fixtures/workspace-contract-tests.swift`](../tools/fixtures/workspace-contract-tests.swift)

> [!WARNING]
> **Known Open Bypasses (`SI-35`) — Review Authored `.dfy` Diffs Against `.dfy.gen`:**
> Four concrete structural-gate bypasses remain open in `tools/src/Trust/proof_additions.swift` (see §4.0 below and [ISSUES.md (`SI-35`)](ISSUES.md#si-35-proofadditions-structural-gate-bypasses-deferred-design-pass)). Until `SI-35` is structurally closed, authored additions inside `.dfy` files must be reviewed against their `.dfy.gen` baselines rather than treating Layer 2 as a complete tamper-proof gate.

---

## 1. Purpose

LemmaSwift lets engineers author helper lemmas, ghost functions, loop hints, and proof assertions directly inside generated `.dfy` files (and standalone `proofFiles`) while preserving those authored additions across Swift regeneration. Because authored Dafny code sits **inside the same verification unit** as the generated Swift translation, a malicious or accidental edit to a `.dfy` file could silently destroy verification soundness — for example by:

- weakening a generated `ensures` or adding an extra `requires false` to a generated method header,
- inserting `assume false;`, `expect false;`, `{:verify false}`, `{:axiom}`, or `decreases *`,
- wrapping a generated method body in `if false { ... }`, returning early, reassigning a generated variable, or shadowing a generated local,
- using an unclosed `/*` block comment, multi-line `@"..."` verbatim string, or `\r`-terminated `//` comment to swallow generated code,
- declaring a bodyless helper lemma (which Dafny treats as an unproved axiom), or
- tampering with `__LemmaSwiftSupport.dfy` or editing a file between planning and verification (TOCTOU).

[DESIGN_WORKSPACE_AND_PROOFS.md](DESIGN_WORKSPACE_AND_PROOFS.md) describes the user-facing workspace workflow. This document specifies the **trusted computing base (TCB)** invariants enforced by [`proof_additions.swift`](../tools/src/Trust/proof_additions.swift) and [`workspace.swift`](../tools/src/Trust/workspace.swift), why each layer exists, the open `SI-35` bypasses, remaining trade-offs, and redesign options.

---

## 2. Defense-in-Depth Architecture

Workspace verification enforces proof integrity through **four independent layers** in sequence:

```
Swift sources + lemmaswift.toml + existing .dfy / .dfy.gen / proofFiles
   │
   ▼  Layer 1: Snapshot & Dependency Pinning (workspace.swift:planWorkspace)
      - Raw-byte snapshots of config, Swift sources, stubs, proofFiles, target outputs
      - Recursive SHA-256 of dependencies, -sdk settings, and compiler -I/-F/-Xcc paths
      - Symlink containment inside proofRoot; __LemmaSwiftSupport.dfy immutability
   │
   ▼  Layer 2: Static Proof-Additions Gate (proof_additions.swift:ProofAdditions.validate)
      - Raw \n-only line split + non-\n break ban (\r, U+2028, U+2029)
      - Exact additions-only subsequence matching + per-line token-identity check
      - Full-token-stream forbidden-construct scan + no duplication of trusted gen lines
      - Structural integrity: headers, bodyless callables, delimiter balance, no exits/assigns/shadowing
   │
   ▼  Layer 3: Isolated Staged Verification + dafny audit (workspace.swift:verifyStagedModule)
      - Isolated temp directory from in-memory artifacts (never trusts on-disk files during run)
      - `dafny verify --verification-time-limit <T> dfyconfig.toml` (`allow-warnings = false`)
      - `dafny audit dfyconfig.toml` parsed & reconciled line-by-line against Swift-emitted axioms
   │
   ▼  Layer 4: Re-Verified Atomic Commit & Manifest Freshness (workspace.swift:commitWorkspace)
      - Re-checks all snapshots, target old-bytes, and dependency hashes before writing
      - Writes changed files atomically, `proof-manifest.json` last (with `verified: Bool`)
      - Partial module selection cannot advance top-level `configurationHash` over stale modules
```

---

## 3. Layer-by-Layer Specification of Current Implementation

### 3.1 Static Proof-Additions Verifier (`proof_additions.swift`)

Entry points: `ProofAdditions.violations(generated:proof:proofName:)` (`L803-869`) and `ProofAdditions.validate(...)` (`L871-876`). Standalone `proofFiles` are validated by passing `generated: ""`.

1. **Line Splitting & Non-`\n` Break Rejection (`L82-87, L387-389, L860-862`):**
   - `splitLines` splits strictly on `\n` (0x0A) without normalizing `\r`.
   - Every added line is rejected if it contains `\r` (0x0D), U+2028, or U+2029 — closing the line-comment smuggling attack where Dafny terminates `//` at `\r` while a `\n`-only matcher treats the rest of the line as a comment.

2. **Strict Additions-Only Subsequence Match (`matchGeneratedLines`, `L288-301, L806-809`):**
   - Greedily matches every line of `generated` in exact order and byte-for-byte text against `proof`. Any modified, deleted, or reordered generated line is rejected immediately.

3. **Full Dafny Lexer & Per-Line Token-Identity Check (`lex` `L151-284`, `tokensByLine` `L303-309`, `L850-859`):**
   - Tracks 0-based line indices across Unicode scalars; handles `//` comments, **nested** `/* ... */` block comments (`L182-199`), verbatim strings `@"..."` with `""` escapes (`L204-219`), regular strings `"..."` (`L222-235`), character literals including `\u{...}`/`\uXXXX` (`L115-148`), word tokens with `'`/`?` (`L89-97`), `{:` attributes (`L255-259`), and 15 multi-char operators (`L18-20`).
   - Compares the `\0`-joined token sequence of every matched generated line in `proof` against its token sequence in `generated`. Any mismatch catches unclosed block comments or multi-line verbatim strings that alter how generated lines lex.

4. **Forbidden Trust / Bypass Construct Scan (`disallowedAttributePairs` `L324-330`, `trustsFact` `L332-360`, `L818-841, L863-865`):**
   - Scans the **full** `proof` token stream and rejects any construct whose token span `[k...end]` touches at least one added line (blocking multi-line splits like `{\n:axiom}` or `decreases\n*`):
     - `assume`, `expect`, `decreases *`, `include "..."` (when not preceded by `.`)
     - `{:axiom}`, `@Axiom`, `{:only}`, `@VerifyOnly`, `{:extern}`
     - `{:verify ...}` unless literally `{:verify true}`
     - `{:termination ...}` unless literally `{:termination true}`
   - Also records every generated line containing a `trustsFact` construct into `trustedGenLines` (`L832-841, L863-865`) and forbids duplicating any such line in added text (preventing copy-pasting a legitimate Swift-emitted `assume {:axiom}` into another branch).

5. **Structural Integrity Checker (`checkStructure`, `L408-799`):**
   Maintains `parenDepth`, `bracketDepth`, and a typed `braceStack: [BraceKind]` (`.container`, `.genMethodBody`, `.genLemmaBody`, `.genFunctionBody`, `.addedBody`, `.attr`, `.expr`), handling `by method {` (`L559-564, L706-711`) and header expression braces:
   - **No bodyless authored callables (`resetHeader`, `L451-463`):** Any authored `method`/`lemma`/`function`/`predicate`/`constructor` header that ends without opening a `{` body is rejected (bodyless Dafny callables act as unproved axioms).
   - **Generated-header integrity (`L565-568, L623-653, L760-791`):**
     - Forbids added `requires` in generated headers (`L777-780`).
     - Allows added header clauses **only** as complete new `ensures`, `reads`, `modifies`, or `decreases` clauses (`L38-40, L786-788`) — *note open `SI-35` #1 below for `{:axiom}` and bodyless generated headers*.
     - Forbids extending or splitting any generated signature or clause.
   - **Delimiter balance & non-wrapping (`AddedRun` `L397-406`, `finishAddedRunBeforeGeneratedToken` `L488-512`):**
     - Every contiguous run of added tokens inside a generated body must never dip below its entry depth (`!run.dipped`) and must restore exact entry depths before the next generated token or EOF — blocking `if false { <gen> }` wrappers, statement splitting, and premature block closure.
   - **Generated function-body integrity (`L497-505`):**
     - No added tokens after any generated expression token (`run.sawGenExprBefore`); added statements before the generated expression must end in `;` or `}` (and if `}`, must start with `assert`, `calc`, `forall`, `reveal`, or `ghost`) — *note open `SI-35` #4 below on parameter shadowing inside `.genFunctionBody`*.
   - **Control-flow attachment check before generated `{` blocks (`L506-510`):**
     - Added tokens immediately preceding a generated `{` must end in `;` or `}` or start a loop clause (`invariant`, `decreases`, `modifies`, `reads`, `ensures`) — *note open `SI-35` #2 below for non-`{` generated statements such as `if`*.
   - **Early-exit, bare-assignment, and shadowing checks (`L656-698`):**
     - Forbids added `return`, `break`, and `continue` inside generated bodies; inside `.genMethodBody` at top paren/bracket depth, forbids bare `:=`/`:|` and block-level `var`/`const` shadowing of `generatedIdentifiers` — *note open `SI-35` #3 and #4 below*.

### 3.2 Merge, Staging, `dafny audit`, and Manifest Integrity (`workspace.swift`)

- **Three-way additions-only merge (`ProofMerge`, `L112-267`):** Extracts gap blocks after validating `proof` against `oldGenerated`, anchors each block against `newGenerated` via `CollectionDifference` (start, end, unique specific line before/after, `emptyBody`, or `bodylessSlotAnchor` for `_pure` slots), throws on ambiguous merge conflicts, and re-runs `ProofAdditions.validate` on the merged result (`L163`).
- **`__LemmaSwiftSupport.dfy` immutability (`L518-534`):** Rejects any hand modification to the support prelude.
- **`proofFiles` validation (`L545-565`):** Safe relative `.dfy` path, no collision with generated files, symlink containment within `proofRoot`, validated via `ProofAdditions.validate(generated: "", ...)`, snapshotted in memory, and included in `dfyconfig.toml` (`allow-warnings = false`, `unicode-char = true`).
- **`dafny audit` line-level reconciliation (`parseDafnyAuditReport` `L689-719`, `auditStagedModule` `L721-798`):**
  - Fails closed if the auditor summary count is missing or differs from the parsed finding lines (`L717, L734-736`).
  - Normalizes raw and symlink-resolved staging prefixes to `relPath` (`L739-755`).
  - Authorizes a finding **only** if `relPath` is a generated artifact (never a standalone `proofFiles` entry), `matchGeneratedLines` maps the finding's line to a generated line `g`, AND either:
    1. `"Declaration has explicit `{:axiom}` attribute."` with `"{:axiom}"` on `genLines[g]` (`//@ extern`, `//@ extern opaque`, `//@ assume_final`), OR
    2. `"Definition has `assume {:axiom}` statement in body."` with `"assume {:axiom}"` on `genLines[g]` (`//@ assume`).
  - Any unexpected finding (e.g. a bodyless declaration, `{:verify false}`, `{:extern}`, or warning-level trust gap Dafny detects that the lexer missed) fails verification.
- **TOCTOU & Manifest Freshness (`L271-305, L374-495, L979-1022`):**
  - Snapshots `lemmaswift.toml`, all compilation sources, stub modules, `proofFiles`, and existing output files; hashes dependencies including `-sdk` `SDKSettings` and `-I`/`-F`/`-Xcc` paths (`L69-106, L318-356`).
  - Re-validates all snapshots and dependencies in `commitWorkspace` (`L374-386`) immediately before atomic writes (`proof-manifest.json` written last).
  - Records `verified: Bool` per module (`false` on `regen`/`--emit-only`, checked as `true` by `freshness`) and only advances top-level `configurationHash` on partial-selection runs when `allModulesMatchConfig` (`L483-487`).

---

## 4. Open Bypasses (`SI-35`), Residual Risks & Subtle Edges

### 4.0 Known Open Structural-Gate Bypasses (`SI-35`)

Four concrete bypasses are currently open in [`tools/src/Trust/proof_additions.swift`](../tools/src/Trust/proof_additions.swift) (see [`ISSUES.md` `SI-35`](ISSUES.md#si-35-proofadditions-structural-gate-bypasses-deferred-design-pass)):

1. **Adding `ensures false` to generated `{:axiom}` or bodyless headers (`L38-40, L786-788`):** `ProofAdditions` permits added `ensures` clauses on generated headers generally, including `//@ extern` / `//@ assume_final` `{:axiom}` declarations whose `{:axiom}` line is already authorized by `workspace.swift:778-782` (turning a trusted declaration into an arbitrary contradiction).
2. **Dangling `if true {} else` before a generated `if` statement (`L506-510`):** `finishAddedRunBeforeGeneratedToken` only guards additions before `nextGeneratedText == "{"`, so an added `if true {} else` immediately before a generated `if` skips the generated statement.
3. **Label and attribute-closing shadowing resets (`L597-614, L664, L698`):** `label L: var x := ...` clears `atStmtStart`, and the closing `}` of a `{:...}` attribute calls `resetAddedStatementState()`, bypassing the `generatedIdentifiers` shadowing check (`L692-696`).
4. **Parameter shadowing inside generated `function` bodies (`L497-505, L659`):** Shadowing and assignment checks run only inside `.genMethodBody`, not `.genFunctionBody`, allowing `var x := 0;` before the generated return expression to shadow a parameter.

Until these are closed structurally (via a Dafny-AST-backed pass or strict immutable generated `.dfy` + `proofFiles`), review diffs of authored `.dfy` files against `.dfy.gen`.

### 4.1 Other Residual Risks & Subtle Edges

1. **Duplicate maintenance between `ProofAdditions` and Dafny's own grammar:**
   - `proof_additions.swift` implements a custom ~880-line Dafny lexer + structural parser. If a future Dafny version adds new syntax (e.g. a new attribute syntax `@...`, a new loop/statement keyword, or a new comment/string escape), `ProofAdditions` could lag behind Dafny.
   - **Mitigation already in place:** `dafny audit` acts as a compiler-backed second line of defense for trust attributes/axioms/bodyless callables, while `ProofAdditions` (plus `.dfy` diff review under `SI-35`) handles structural integrity.
2. **`_pure` bodyless slots (`bodylessSlotAnchor`, `workspace.swift:247-267`):**
   - When a `//@ pure` Swift function contains a loop (`while`/`for`/`reduce`), `dafny.swift:1488-1491` emits a bodyless `function F_pure(...)` declaration so the user can author its body in `.dfy`.
   - `ProofAdditions` must allow the user to supply a `{ ... }` body for that generated bodyless slot while still forbidding bodyless authored callables and forbidding tampering with any other generated declaration. If the user forgets to supply the body, `dafny audit` flags the bodyless function and rejects the module!
3. **Standalone single-file `lemmaswift check file.swift` (`cli.swift:122-139`, `dafny.swift:1551-1566`):**
   - Runs `dafny verify --allow-warnings=false` on freshly emitted Dafny with no user additions, so `ProofAdditions` isn't needed — and `dafny audit` is not run. That is fine because there are no authored `.dfy` files, though an `--audit` flag on single-file `check` could surface Swift-level `//@ extern`/`//@ assume` counts directly.
4. **Dafny `ghost` mutation / aliasing via authored `lemma`s:**
   - `ProofAdditions` blocks bare `:=`/`:|` assignments inside `.genMethodBody`, and Dafny itself forbids `lemma`s from having `modifies` clauses or mutating caller locals (except via explicit `out` parameters). An authored `ghost var y := ...` or `lemma` call `L(x);` is therefore guaranteed not to alter non-ghost control flow or return values — *provided* an authored `method` with return values isn't called to reassign a generated local (which the bare-assignment ban already blocks) and subject to `SI-35` #3–#4 above. LemmaSwift generates only value-type `datatype`s and `type T(!new)` (no Dafny `class`/heap references), so no authored `method` can mutate caller state via heap aliasing.

---

## 5. Design Alternatives (Comparison)

| Approach | Strength Against Structural Bypass (`if false { ... }`) | Strength Against New Dafny Syntax | Implementation Complexity | Verdict |
| --- | --- | --- | --- | --- |
| **1. Current dual gate: `ProofAdditions` (lexer + structural checker) + `dafny audit` reconciliation** | **Partial (see `SI-35`)** — checks token identity, headers, balance, exits, assignments, shadowing, with 4 open bypasses requiring `.dfy` diff review | **High** for trust axioms (`dafny audit`), medium for new control-flow syntax | Medium (~880 LOC, self-contained, zero external deps) | **Current (redesign tracked under `SI-35`)** |
| **2. Replace `ProofAdditions` with `dafny audit` alone** | **None** (`dafny audit` does not know which lines were generated vs. hand-edited) | High | Low | **Unsound (Rejected)** |
| **3. Forbid inline edits inside generated `.dfy` completely (external `proofFiles` only)** | **Trivial** (generated `.dfy` is 100% immutable!) | **Highest** (only `dafny audit` + `include`-free check needed on `proofFiles`) | Very low | **Worth considering for a strict mode**, but loses inline loop hints / `assert` / `calc` inside generated method bodies |
| **4. Parse both `.dfy.gen` and `.dfy` with Dafny's own AST (`dafny format` / compiler plugin)** | **Highest** (exact Dafny AST diff) | **Highest** (tracks Dafny grammar automatically) | High (couples tightly to Dafny internal APIs / .NET plugin build) | Overkill while Option 1 + `dafny audit` holds |

---

## 6. Open Questions

1. Should we add an optional `strictProofFilesOnly = true` workspace flag (Alternative 3) for high-assurance modules that want generated `.dfy` files to be 100% read-only with all authored lemmas living in `proofFiles`?
2. Should single-file `lemmaswift check file.swift` expose an `--audit` option (or print the count of Swift-declared `{:axiom}` / `assume {:axiom}` trust boundaries) for parity with workspace verification?
3. Should we eliminate bodyless `_pure` slots in `.dfy` (replacing them with a clear diagnostic when `//@ pure` wraps a loop, or requiring an explicit `//@ spec` expression in Swift) so `.dfy.gen` never contains an unverified bodyless declaration?
