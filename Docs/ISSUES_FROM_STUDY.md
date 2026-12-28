# Issues & Improvements from the KitchenScale A/B Case Study

> **Source Study:** Controlled two-agent comparison (**Plain Swift 6** vs. **LemmaSwift**) building **KitchenScale** — an offline 3-tab iOS 17+ iPhone app (Exact Rational Recipe Scaler & Unit Converter, Baker's Math Sourdough Solver, and Multi-Dish Backward Cooking Timeline with single-oven temperature/rack constraints and live `+Delay` ripple).
>
> **Audited Baseline:** `LemmaSwift` `main` at `61d16d9` (2026-12-21), Apple Swift 6.4.4 / Xcode 27.3, Dafny 4.11.0, arm64 macOS 26.0, `integerModel = "swiftChecked"`, `textProfile = "opaque"`, `dafny audit` = **0 findings** (`1,637` verified obligations).
>
> **Related:** [ISSUES.md](ISSUES.md), [SUBSET.md](SUBSET.md), [ANNOTATIONS.md](ANNOTATIONS.md), [DESIGN_WORKSPACE_AND_PROOFS.md](DESIGN_WORKSPACE_AND_PROOFS.md), [DESIGN_SPECIFICATIONS_AND_GHOSTS.md](DESIGN_SPECIFICATIONS_AND_GHOSTS.md).

---

## 1. Study Context & Key Empirical Signal

Two isolated agents received the same neutral product & behavioral specification with unconstrained API design (Option A). Neither side was a strawman: the Plain Swift agent built a disciplined Swift 6 core (`PositiveRational`, 128-bit overflow-free rational math, validated `Codable`, event-segment oven scheduling, 38 Swift Testing tests), and the LemmaSwift agent verified all three domains under `swiftChecked` with zero axioms/assumes/externs (`1,741` executable verified Swift LOC, `446` `//@` contract lines, `2,797` authored Dafny proof lines — `1.86×` verification-to-executable ratio).

| Metric / Outcome | Plain Swift 6 | LemmaSwift (`61d16d9`) |
| --- | --- | --- |
| **End-to-end build time** | ~16 min | ~121 min (~7.5× slower; 15 check/fix iterations) |
| **Verification gate (`./verify.sh`)** | `13.9s` (38 Swift Testing tests) | `8m 16s` (`regen` ~2m15s, `freshness` ~3m35s, Dafny ~1–2m) |
| **Static catches before running tests** | 0 | **6** (div-by-zero branch in `Rational.compare`, unchecked `end - start` 64-bit subtraction overflow, 2 corrupted-schedule invariant gaps, array & map capacity bounds) |
| **Corrupted input schedule to `delayStep`** | **Silently accepted** (`end - start != duration`, conflicting completed oven steps, `Int.min`) | **Rejected fail-closed** on all 3 cases |
| **Corrupted JSON `{"numerator":1,"denominator":0}`** | **Rejected cleanly** in custom `Codable` `init(from:)` | **Silently decoded**, bypassed `//@ requires isCanonical`, **crashed Swift (`Division by zero`, exit 133)** |
| **128-bit intermediate rational math** | Exact (`(2^62+1)/2 + (2^62+1)/2`, `Rational(Int64.min, 2)`) | False `.arithmeticOverflow` (64-bit intermediates only) |
| **Z3 verification stability** | Deterministic (`0.007s`) | Borderline timeout flakiness on `TimelineScheduler_delayStep` under wall-clock `--verification-time-limit` |
| **Scheduling & unverified-glue quality** | Hot Garlic Bread at 7:00 PM; exact `0.004 kg` formatting | Garlic Bread 80m early (`5:40 PM`); `"0 kg"` in unverified `Double`/`NumberFormatter` glue |

This document distills the overarching safety lesson and **11 concrete, code-grounded improvements** (`KS-01`–`KS-11`) so the empirical lessons from KitchenScale stay actionable rather than getting buried.

---

## 2. The Safety Paradox: Where Plain Swift Was Actively Safer Than LemmaSwift

The most surprising finding of the KitchenScale study is that **in several concrete runtime scenarios, the unconstrained Plain Swift 6 app was safer than the formally verified, 0-axiom LemmaSwift app** — not because formal verification failed mathematically, but because working inside LemmaSwift's current subset forced the verified codebase to **trade away Swift's own type-system and runtime safety defenses**:

1. **Precondition-Only Verification Weakened Swift Type Encapsulation (`KS-09`):**
   - Plain Swift made invalid numbers *unrepresentable* across both Swift callers and disk persistence (`PositiveRational`, `private init(uncheckedNumerator:)`, and custom validated `Codable` `init(from:)`). Corrupted JSON (`{"numerator":1,"denominator":0}`) fails cleanly inside `JSONDecoder`, and unreduced JSON (`{"numerator":2,"denominator":4}`) normalizes automatically to `1/2`.
   - Because LemmaSwift cannot verify custom `Codable` `init(from:)` or enforce struct-level type invariants across unverified callers, the verified `Rational` struct exposed `public init(uncheckedNumerator:uncheckedDenominator:)` + synthesized `Codable` and pushed canonicality into `//@ requires isCanonical`. Any unverified caller (persistence, SwiftUI, external modules) can bypass those Dafny preconditions — causing **real `Fatal error: Division by zero` and `SIGTRAP` (`exit 133`) crashes inside 0-axiom `swiftChecked` verified methods** (`compare(to:)`, `adding`, `negated`).
   - *Lesson:* A formal `//@ requires` precondition only protects verified callers. Whenever LemmaSwift forces users to weaken Swift's own compile-time encapsulation or deserialization checks, the shipped binary can become **less** safe at its real-world boundaries than idiomatic Swift.

2. **Missing Safe Stdlib Primitives Forced Trickier, More Fragile Algorithms (`KS-08`):**
   - Plain Swift used Swift's built-in 128-bit full-width arithmetic (`Int64.multipliedFullWidth(by:)`, `UInt64.dividingFullWidth(_:)`, `.magnitude`), achieving overflow-free 6-line rational comparison and exact 128-bit intermediate addition with zero false overflows (`(2^62+1)/2 + (2^62+1)/2`, `Rational(Int64.min, 2)`).
   - Because LemmaSwift does not model those primitives, the LemmaSwift core fell back to 64-bit `adding` (throwing false `.arithmeticOverflow` on valid sums) and had to invent a recursive continued-fraction comparator (`comparePositive`) — which is ironically where one of the bugs Dafny caught (a division-by-zero branch in `compare`) originated in the first place.

3. **Verification Budget Drain Created an "Unverified Glue Spillover" Trap (`KS-11`):**
   - Spending ~2 hours (and 15 check/fix iterations) discharging 1,637 Dafny obligations left less engineering budget for the unverified `compilationSources` glue (`Formatting.swift`, excluded because `textProfile = "opaque"` forbids string formatting/parsing) and for broader runtime tests (17 tests vs. 38 in Plain Swift).
   - While Plain Swift wrote exact integer long-division decimal formatting with adaptive precision, LemmaSwift's unverified `Formatting.swift` fell back to `Double` + `NumberFormatter` — silently rendering a positive ingredient (`1/250 kg = 0.004 kg`) as **`"0 kg"`**, rejecting 7-digit decimals with `.nonPositiveQuantity`, and accepting malformed `"1.+5"` as `21/20`.

4. **The Symmetric Picture (Why Verification Must Be Strictly Additive):**
   - Conversely, inside verified stateful entry points, **LemmaSwift was strictly safer than Plain Swift**: Plain Swift silently accepted corrupted schedules in `delayStep` (`end - start != duration`, conflicting completed oven steps, `startMinute = Int.min`) and crashed with `SIGTRAP` (`exit 133`) on unchecked subtraction in `MealSchedule.delayFromTargetMinutes`, whereas LemmaSwift rejected all corrupted schedules fail-closed and eliminated unchecked arithmetic traps across the verified core.
   - **Design Principle for LemmaSwift:** Formal verification must **compose additively with Swift's native safety mechanisms (`private` invariants, wrapper types, validated `Codable`, safe stdlib numeric ops, high-craft formatting), never force engineers to downgrade them**.

---

## 3. Prioritized Summary Table

| ID | Tier | Area | Summary | Exact Code Location | Related `ISSUES.md` |
| --- | --- | --- | --- | --- | --- |
| [KS-01](#ks-01-proofmerge-temp-renumbering-cascades-and-missing-filename) | **Quick Win** | Workspace / `ProofMerge` | Single flat `DafnyNameAllocator` counter causes cross-file `res0 -> res1` / `tmp1 -> tmp2` cascades; `ProofMerge` omits `proofName` from conflict errors | [`dafny.swift:187-214`](../tools/src/Core/dafny.swift#L187-L214), [`workspace.swift:127,153`](../tools/src/Trust/workspace.swift#L127-L153) | — |
| [KS-02](#ks-02-compilersession-per-query-disk-rereads-on2-type-scans-and-sourcekit-latency) | **Quick Win** | Frontend Performance | `validateSnapshot()` re-reads all files from disk twice per `symbol(at:)`; `type(at:length:)` does `O(N)` linear scans; `cursorinfo` omits `key.reuseastcontext` | [`sourcekit.swift:641-705`](../tools/src/Compiler/sourcekit.swift#L641-L705) | — |
| [KS-03](#ks-03-accept-swiftsendable-in-generic-constraints) | **Quick Win** | Generics / Swift 6 | Rejects `<State: Equatable & Sendable>` despite already treating `Sendable` as benign on nominal declarations | [`nominals.swift:75-165`](../tools/src/Frontend/nominals.swift#L75-L165) | — |
| [KS-04](#ks-04-multi-line--specification-clauses) | **Quick Win** | Annotations | Single-line `//@` parser rejects multi-line `switch` postconditions (`unsupported specification directive: //@ case`), forcing 500-char lines | [`annotations.swift:125-160`](../tools/src/Compiler/annotations.swift#L125-L160) | — |
| [KS-05](#ks-05-deterministic-z3-rlimit-fast-hash-freshness-and-filtered-check) | **Medium** | Verification UX / CI | Wall-clock `--verification-time-limit` causes CI flakiness; `freshness` always re-runs full 3.5m SourceKit render; no `check --filter` | [`workspace.swift:825-828,976-984`](../tools/src/Trust/workspace.swift#L825-L828) | — |
| [KS-06](#ks-06-restore-automatic-termination-inference-for-pure-while-conditions) | **Medium** | Loop Lowering | Unconditional `while true { if !(cond) { break; } }` breaks Dafny termination inference on 100% of `while` loops (contradicts `ANNOTATIONS.md`) | [`transform.swift:739-765`](../tools/src/Core/transform.swift#L739-L765) | `SI-06` |
| [KS-07](#ks-07-pure-postconditions-and-bounded-int-quantifier-binders) | **Medium** | Specs & `//@ pure` | Non-opaque `//@ pure` detaches `ensures` onto `_ensures` lemmas; `forall(t: int, ...)` mismatches `SwiftInt` params under `swiftChecked` | [`dafny.swift:1344-1378`](../tools/src/Core/dafny.swift#L1344-L1378), [`spec.swift`](../tools/src/Compiler/spec.swift) | `EN-25` |
| [KS-08](#ks-08-model-128-bit-full-width-integer-stdlib-primitives) | **Medium** | Stdlib Builtins | Model `multipliedFullWidth(by:)`, `dividingFullWidth(_:)`, and `Int.magnitude` as zero-axiom pure arithmetic builtins | [`expressions-stdlib.swift`](../tools/src/Frontend/expressions-stdlib.swift), [`dafny.swift`](../tools/src/Core/dafny.swift) | `EN-08` |
| [KS-09](#ks-09-struct-level--invariant-and-verified-codable-deserialization-boundaries) | **Architectural** | Soundness Boundary | Precondition-only invariants (`//@ requires isCanonical`) can be bypassed across JSON/UI boundaries, causing runtime crashes (`Division by zero`) | [`resolve.swift`](../tools/src/Frontend/resolve.swift), [`nominals.swift`](../tools/src/Frontend/nominals.swift) | `EN-13` |
| [KS-10](#ks-10-mutable-loop--ghost-var-for-skolem-witnesses) | **Architectural** | Proof Ergonomics | Existential trigger starvation forced allocating unused runtime Swift arrays (`placedIndices`, `placedTopoPos`) inside production code solely for Z3 | [`statements.swift`](../tools/src/Frontend/statements.swift), [`transform.swift`](../tools/src/Core/transform.swift) | `EN-25` |
| [KS-11](#ks-11-shrink-unverified-glue-spillover-per-file-text-profiles-and-en-11) | **Architectural** | Strings & Equality | Module-wide `textProfile = "opaque"` pushed formatting/parsing into unverified `compilationSources` (where 40% of findings clustered); custom `==` forced canonical-only `Rational` | [`config.swift`](../tools/src/CLI/config.swift), [`nominals.swift`](../tools/src/Frontend/nominals.swift) | `EN-11`, `EN-08` |

---

## 4. Tier 1 — High-ROI Quick Wins

### KS-01: `ProofMerge` Temp-Renumbering Cascades and Missing Filename
- **Evidence:** Adding `Units.swift` (with `enum CulinaryUnit { case g, ... }`) shifted `res0 -> res1` and `tmp1 -> tmp2` inside untouched `Rational.dfy`, aborting `lemmaswift regen` with:
  ```text
  lemmaswift: Proof merge conflict near generated line 309: manual additions need an explicit port
  ```
  The diagnostic did not name `Rational.dfy`, requiring manual diffs across 7 `.dfy` files.
- **Root Cause:**
  1. [`dafnyGlobalNames`](../tools/src/Core/dafny.swift#L229-L280) puts every unqualified enum constructor (`g`) into `globalNames.occupied`. Inside [`DafnyContext.prepare`](../tools/src/Core/dafny.swift#L140-L146), a local variable `let g = gcd(...)` in `Rational.swift` collides with `CulinaryUnit.g`, allocates `g0`, and increments the **single shared `counter`** in [`DafnyNameAllocator`](../tools/src/Core/dafny.swift#L187-L214) from `0` to `1` — shifting `fresh("res")` from `res0` to `res1` and every `tmpN` in the method.
  2. [`ProofMerge.merge`](../tools/src/Trust/workspace.swift#L132-L154) and [`ProofMerge.additions`](../tools/src/Trust/workspace.swift#L117-L128) accept `proofName: String`, yet omit `proofName` from both thrown `TranslationError` messages (lines 127 and 153).
- **Proposed Fix:**
  1. Include `\(proofName)` in [`workspace.swift:127`](../tools/src/Trust/workspace.swift#L127) and [`workspace.swift:153`](../tools/src/Trust/workspace.swift#L153).
  2. Replace `private var counter = 0` in [`DafnyNameAllocator`](../tools/src/Core/dafny.swift#L190) with per-prefix counters `private var counters: [String: Int] = [:]` so colliding `g -> g0` never renumbers `res0` or `tmp0`.
  3. *(Follow-up)* Scope or qualify enum constructor names (`CulinaryUnit_g` or `CulinaryUnit.g`) so adding an enum case in one file never collides with local variable names in unrelated files.
- **Acceptance:** Adding a new Swift file with `enum E { case g, r, i }` does not change any generated identifier or trigger `ProofMerge` conflicts in an untouched sibling `.dfy` file; any true merge conflict prints `<proofName>:<line>`.

### KS-02: `CompilerSession` Per-Query Disk Re-Reads, `O(N^2)` Type Scans, and SourceKit Latency
- **Evidence:** On a 7-file verified core (`2,378` LOC), `lemmaswift regen` took `2m 15s` before Dafny started, and `lemmaswift freshness` took `3m 35s`.
- **Root Cause in [`sourcekit.swift:641-705`](../tools/src/Compiler/sourcekit.swift#L641-L705):**
  1. `validateSnapshot()` reads every source file in the module (`for (path, data) in snapshots { try Data(contentsOf: ...) == data }`) **twice on every `symbol(at:)`** (lines 642 & 651) and **once on every `type(at:length:)`** (line 692), even when [`resolve.swift:1423-1429`](../tools/src/Frontend/resolve.swift#L1423-L1429) already copied all sources into a private process-owned temp directory.
  2. `type(at:length:)` (line 693) performs an unindexed linear filter `report.types.filter { $0.offset == offset && $0.length == length }` on every AST expression (`O(N^2)` per file).
  3. `symbol(at:)` (lines 647–650) omits `key.reuseastcontext: 1` when issuing `source.request.cursorinfo`.
- **Proposed Fix:**
  1. Build a dictionary index `[TypeSpanKey: Set<String>]` once in `CompilerSession.init` so `type(at:length:)` is `O(1)`.
  2. Skip redundant mid-session `Data(contentsOf:)` loops when operating on a private owned staging directory (or validate once at session open + close instead of per AST node).
  3. Benchmark passing `"key.reuseastcontext": 1` in `symbol(at:)` and confirm identical binding output across `tools/check.sh`.
- **Acceptance:** Full `tools/check.sh` passes with zero semantic regressions; KitchenScale `lemmaswift regen` wall-clock time drops materially (target >3× reduction).

### KS-03: Accept `Swift.Sendable` in Generic Constraints
- **Evidence:** Declaring `public struct UndoHistory<State: Equatable & Sendable>` failed translation because `Sendable` was rejected in generic parameter lists, forcing Swift 6 code to split out `extension UndoHistory: Sendable where State: Sendable {}`.
- **Root Cause:** [`nominals.swift:75-165`](../tools/src/Frontend/nominals.swift#L75-L165) restricts generic constraints to `Swift.Equatable` (`s:SQ`) and `Swift.Hashable` (`s:SH`), even though [`nominals.swift:737`](../tools/src/Frontend/nominals.swift#L737) already treats `Sendable` as a benign marker on nominal declarations.
- **Proposed Fix:** Resolve `Swift.Sendable` (`s:s8SendableP`) via SourceKit in `resolvedSwiftEqualityConstraint` and `whereClauseSupportsOnlyEquatable` (including inside `CompositionTypeSyntax` like `Equatable & Sendable`), treating it as a sound no-op marker in single-threaded Dafny value lowering.
- **Acceptance:** Generic structs and functions constrained with `Sendable` or `Equatable & Sendable` (and `where T: Sendable`) verify identically to their unconstrained/extension-split equivalents; bogus user-defined `protocol Sendable {}` shadowing `Swift.Sendable` is still rejected via USR check.

### KS-04: Multi-Line `//@` Specification Clauses
- **Evidence:** Formatting a `switch` postcondition across lines in `Recipe.swift` failed immediately:
  ```text
  lemmaswift: Recipe.swift:84:5: unsupported specification directive: //@ case
  ```
  This forced 300–600 character single-line `//@ ensures` clauses across `Units.swift`, `BakersMath.swift`, and `Timeline.swift`.
- **Root Cause:** [`AnnotationScanner.read`](../tools/src/Compiler/annotations.swift#L125-L160) splits every `//@` line comment on its first word and requires that word to be in `markers ∪ clauses`.
- **Proposed Fix:** Support explicit continuation lines (e.g., `//@   ...` with >=2 spaces after `//@`, or `//@|` / `/*@ ... @*/` block comments) appended to the preceding clause before `SpecificationSource` synthesis, preserving line-number mapping for diagnostics.
- **Acceptance:** Multi-line `//@ ensures switch \result { ... }` and multi-line quantified `//@ invariant` clauses parse, typecheck, and report accurate source spans on errors.

---

## 5. Tier 2 — Medium-Effort Reliability & Proof-Ergonomics Upgrades

### KS-05: Deterministic Z3 `--rlimit`, Fast Hash `freshness`, and Filtered `check`
- **Evidence:**
  1. [`workspace.swift:825-828`](../tools/src/Trust/workspace.swift#L825-L828) runs `dafny verify --verification-time-limit <seconds>` (wall-clock time). On unmodified `kitchenscale-lemmaswift`:
     - Agent run (idle, `--timeout 30`): `1637 verified, 0 errors`.
     - Independent `./verify.sh` rerun (`--timeout 30`, light parallel compile): **`1636 verified, 0 errors, 1 time out`** (`TimelineScheduler_delayStep`).
     - Isolated `dafny verify --verification-time-limit 60 --filter-symbol=TimelineScheduler_delayStep`: **`11 verified, 0 errors, 2 time outs`** (`104.37s`).
     - Full `dafny verify --verification-time-limit 60` (20s later): **`1637 verified, 0 errors`** (`70.23s`).
  2. [`workspace.swift:976-984`](../tools/src/Trust/workspace.swift#L976-L984) re-runs the entire Swift→SourceKit→SILGen pipeline inside `lemmaswift freshness` (`3m 35s`), even though `proof-manifest.json` already records SHA-256 hashes of all inputs, compiler flags, toolchain, dependencies, generated baselines, authored proofs, and `dfyconfig.toml`.
- **Proposed Fix:**
  1. Add `--rlimit <N>` (and `resourceLimit` in `lemmaswift.toml`) forwarding Dafny's deterministic `--resource-limit`, alongside `--timeout`.
  2. Add `lemmaswift check --filter <symbol>` (reusing up-to-date `.dfy.gen` when source/compiler hashes match) so proof iteration stays inside `lemmaswift`.
  3. Make `lemmaswift freshness` verify manifest hashes + `verified == true` + `ProofAdditions.validate` in `< 1s` by default, with `--rerender` / `--deep` for full re-translation verification.
- **Acceptance:** Re-running `lemmaswift freshness` after `lemmaswift check` finishes in `< 1s` while still rejecting any edit to Swift sources, dependencies, `.dfy`, `.dfy.gen`, `dfyconfig.toml`, or `lemmaswift.toml`; `--rlimit` produces identical pass/fail results independent of host CPU load.

### KS-06: Restore Automatic Termination Inference for Pure `while` Conditions
- **Evidence:** Every single `while` loop in KitchenScale (30+ loops, including trivial `while i < n`) failed Dafny with `Error: cannot prove termination; try supplying a decreases clause for the loop`, contradicting [`Docs/ANNOTATIONS.md`](ANNOTATIONS.md).
- **Root Cause:** [`DafnyLowering.loop`](../tools/src/Core/transform.swift#L739-L765) unconditionally emits `while true { if !(test) { break; } ... }` (introduced when fixing `SI-06` so condition evaluation checks run inside the loop). Moving the guard inside the body hides the loop bound from Dafny's termination heuristic.
- **Proposed Fix:** Check whether lowering `condition` produces zero emitted prelude statements (i.e., pure, side-effect-free, trap-free expression such as `i < count` on already-typed `SwiftInt` locals/fields). When empty, emit `while <cond>` directly; fall back to `while true { ... if !(test) { break; } }` only when evaluating `condition` emits safety assertions or helper calls.
- **Acceptance:** All `SI-06` regression cases in `tools/test-soundness.sh` remain sound, while `while i < n { i += 1 }` verifies in Dafny without a manual `//@ decreases` clause.

### KS-07: `//@ pure` Postconditions and Bounded `Int` Quantifier Binders
- **Evidence:**
  1. In [`dafny.swift:1344-1378`](../tools/src/Core/dafny.swift#L1344-L1378), `//@ pure` functions attach `ensures` to the Dafny `function` header **only** if `//@ opaque` is also specified; otherwise `ensures` is emitted only on a separate `lemma <name>_ensures(...)` that callers never see automatically (e.g., `assert g != 0` after `gcd` failed until `//@ opaque` was added).
  2. Under `swiftChecked`, `forall(t: int, activeOvenCountPrefix(..., minute: t, ...) <= capacity)` failed Dafny subset checking (`value does not satisfy the subset constraints of 'SwiftInt'`), requiring repetitive `-9_223_372_036_854_775_808 <= t && t <= 9_223_372_036_854_775_807 ==>` guards in Swift specs.
- **Proposed Fix:**
  1. Attach `ensures` directly on `//@ pure` `function` headers (preserving `_ensures` only if needed for non-trivial inductive proofs, or proving why a separate lemma is needed and documenting it cleanly).
  2. Support `forall(t: Int, ...)` / `exists(t: Int, ...)` lowering to `forall t: SwiftInt :: ...` alongside mathematical `forall(t: int, ...)` (`int`).
- **Acceptance:** Callers of recursive `//@ pure` functions observe their `//@ ensures` postconditions without forcing `//@ opaque`; `forall(t: Int, f(t))` typechecks directly against `SwiftInt`-typed functions.

### KS-08: Model 128-Bit Full-Width Integer Stdlib Primitives (Extending `EN-08`)
- **Evidence:** Plain Swift achieved exact, false-overflow-free rational addition (`(2^62+1)/2 + (2^62+1)/2 == 2^62+1`) and 6-line total comparison using Swift's `Int64.multipliedFullWidth(by:)`, `UInt64.multipliedFullWidth(by:)`, `UInt64.dividingFullWidth(_:)`, and `Int64.magnitude`. Without these, LemmaSwift threw false `.arithmeticOverflow` on addition and had to implement a recursive continued-fraction comparator.
- **Proposed Fix:** Add `multipliedFullWidth(by:)`, `dividingFullWidth(_:)`, and `.magnitude` for signed/unsigned 64-bit integers as zero-axiom pure-arithmetic `BuiltinOp`s (trivial in Dafny's unbounded `int`, with explicit `dividend.high < divisor` / `divisor != 0` preconditions on `dividingFullWidth`).
- **Acceptance:** Cross-checked against compiled Swift (`EN-17` conformance tests) on boundary values (`Int64.min`, `Int64.max`, `UInt64.max`, negative × positive products).

---

## 6. Tier 3 — Strategic Architectural Upgrades

### KS-09: Struct-Level `//@ invariant` and Verified `Codable` Deserialization Boundaries
- **Evidence (Sharpest Soundness-at-the-Boundary Finding):** Plain Swift made invalid rationals unrepresentable via `PositiveRational`, `private init(uncheckedNumerator:)`, and custom validated `Codable` `init(from:)`. In LemmaSwift, `Rational` exposed `public init(uncheckedNumerator:uncheckedDenominator:)` + synthesized `Codable` and relied on `//@ requires isCanonical` on methods. Feeding corrupted JSON `{"numerator":1,"denominator":0}` into `JSONDecoder` **succeeded silently** and then **crashed verified Swift methods with `Fatal error: Division by zero` (`exit 133`)** (`compare(to:)`, `adding`); `{"numerator":-9223372036854775808,"denominator":1}` crashed `negated()` with `SIGTRAP` (`exit 133`).
- **Why It Matters:** `//@ requires` only constrains verified callers. Real iOS apps ingest JSON from disk, network, and SwiftUI forms. Without type-level invariants or a verified deserialization gate, unverified callers can defeat a 0-axiom `swiftChecked` proof at runtime.
- **Proposed Direction (see [DESIGN_TYPE_INVARIANTS.md](proposals/DESIGN_TYPE_INVARIANTS.md), especially [§4 Codable and Decodable Boundary Gate](proposals/DESIGN_TYPE_INVARIANTS.md#4-codable-and-decodable-boundary-gate)):**
  1. Support opt-in struct-level `//@ invariant <pred>` (automatically added as postcondition on all verified `init`s and precondition on methods, and tracked recursively like `SwiftData` validity).
  2. Allow verified static factory methods inside a struct to call `private` memberwise initializers while keeping unchecked construction uncallable from outside the struct.
  3. Pair with a lint/warning (or verified `validate() throws` hook) whenever a `Codable` struct with `//@ invariant` / `//@ requires` uses unvalidated synthesized `Decodable`.

### KS-10: Mutable Loop `//@ ghost var` for Skolem Witnesses
- **Evidence:** In `Timeline.swift`, Dafny's triggerless `{:nowarn}` existential invariants (`forall a :: ... ==> exists b :: ...`) starved Z3 and triggered 30s–60s timeouts. To make `delayStep` verify, the engineer had to allocate and mutate **unused production runtime Swift arrays** (`sourceIndices: [Int]`, `placedIndices: [Int]`, `placedTopoPos: [Int]`) purely as Skolem witness maps for Dafny.
- **Proposed Direction (extending [DESIGN_SPECIFICATIONS_AND_GHOSTS.md](DESIGN_SPECIFICATIONS_AND_GHOSTS.md)):**
  - Support mutable `//@ ghost var` locals (including ghost arrays/maps updated via `//@ ghost ...` statements inside loop bodies) that lower to Dafny `ghost var` and emit **zero Swift runtime code**.
  - This keeps executable Swift idiomatic and zero-overhead while eliminating existential trigger starvation in complex imperative algorithms.

### KS-11: Shrink "Unverified Glue Spillover" (Per-File Text Profiles & `EN-11`)
- **Evidence:**
  1. Because `lemmaswift.toml` enforces one `textProfile` per module (`opaque` for full Unicode safety on recipe/dish titles), all parsing and formatting (`Formatting.swift`, 296 LOC) had to be excluded into unverified `compilationSources`. Four of the ten adversarial findings on the LemmaSwift app clustered in that single unverified file (`"0 kg"` for `0.004 kg`, 6-digit decimal cap, `"1.+5"` accepted, `Double`/`NumberFormatter` fallback).
  2. Lack of custom `Equatable` ([`EN-11`](ISSUES.md#en-11-custom-equatable-and-hashable-law-checking)) forced canonical-only `Rational` storage + a Bézout/Euclid uniqueness proof (`RationalProofs.dfy`) just to use `==`.
- **Proposed Direction:**
  - Allow **per-file `textProfile` overrides** (or a verified ASCII-parsing helper submodule) so apps can keep `opaque` Unicode on domain models while still verifying ASCII numeric parsers/formatters under `asciiNoCR`.
  - Prioritize [`EN-11`](ISSUES.md#en-11-custom-equatable-and-hashable-law-checking) ([DESIGN_CUSTOM_EQUATABLE.md](proposals/DESIGN_CUSTOM_EQUATABLE.md)) for value types whose logical equality is coarser than structural equality (rationals, SemVer, case-insensitive identifiers).

---

## 7. What Worked Well (Preserve These Properties)

Any refactoring for `KS-01`–`KS-11` should preserve the exact strengths that let LemmaSwift beat Plain Swift on KitchenScale:
- **`swiftChecked` as default:** Caught real 64-bit signed subtraction overflow and array/map capacity traps statically before tests ran.
- **Unconditional postcondition enforcement on complex entry points:** Forced `TimelineScheduler.delayStep` to validate every corrupted-schedule case fail-closed, catching 3 bugs that Plain Swift silently accepted.
- **Zero-axiom `dafny audit` reconciliation & standalone `proofFiles`:** Kept 2,658 lines of heavy algebraic/combinatorial Dafny proofs cleanly decoupled from Swift source with strictly 0 trust escapes.
- **Comments-only in-place Swift 6 compilation:** Verified core linked cleanly into a zero-warning iOS 17 Simulator SwiftUI binary with `swift-version 6` strict concurrency.
