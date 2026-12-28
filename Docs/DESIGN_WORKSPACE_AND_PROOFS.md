# Design: Workspaces, Additions-Only Proof Merging, and Verification Artifacts

> **Status:** Implemented  
> **Reference:** [SUBSET.md §Contracts, ghost state, and workspaces](SUBSET.md#contracts-ghost-state-and-workspaces), [PROOF_PATTERNS.md](PROOF_PATTERNS.md), [ANNOTATIONS.md](ANNOTATIONS.md)  
> **Implementation:** [`tools/src/CLI/config.swift`](../tools/src/CLI/config.swift), [`tools/src/Trust/workspace.swift`](../tools/src/Trust/workspace.swift), [`tools/src/Core/dafny.swift`](../tools/src/Core/dafny.swift), [`tools/src/Core/dafny-support.swift`](../tools/src/Core/dafny-support.swift)  
> **Tests:** [`tools/test-workspace.sh`](../tools/test-workspace.sh), [`tools/test-workspace-proof.sh`](../tools/test-workspace-proof.sh), [`tools/test-root-proof.sh`](../tools/test-root-proof.sh)

---

## 1. Problem Statement

Non-trivial Swift verifications require hand-authored Dafny proof assistance (inductive lemmas, helper ghost functions, `assert`/`calc` hints, or relational theorems across multiple functions). Yet regenerated `.dfy` files must never:

1. overwrite or silently discard authored proofs when Swift code evolves;
2. allow an authored edit to silently delete or weaken a generated contract, safety assertion, or method body; or
3. publish unverified `.dfy` / manifest artifacts to disk when Dafny verification fails or when inputs change concurrently.

LemmaSwift solves this through a **baseline-plus-additions workspace model** paired with staged verification and cryptographic freshness manifests.

---

## 2. Artifact Layout per Configured Module

Each `[[modules]]` entry in `lemmaswift.toml` (supporting single-line and multi-line TOML arrays with `#` comments and trailing commas) produces artifacts under its `proofRoot`:

| Artifact | Owner | Purpose |
| --- | --- | --- |
| `<File>.dfy.gen` | Generator (read-only baseline) | Exact freshly rendered Dafny for `<File>.swift`. Never edited by hand. |
| `<File>.dfy` | Generator + Author (additions-only) | Baseline lines from `.dfy.gen` plus preserved authored lemmas, assertions, ghost helpers, and proof bodies. |
| `__LemmaSwiftSupport.dfy` | Generator (on demand) | Shared per-module Dafny support types/helpers required by the module's IR. |
| `<ProofFile>.dfy` (`proofFiles`) | Author | Standalone Dafny proof files for multi-function algebraic, refinement, or system-level theorems, automatically included in `dfyconfig.toml`, `check`, and `freshness`. |
| `dfyconfig.toml` | Generator | Pinned Dafny project configuration (`unicode-char = true`, explicit `includes` list). |
| `proof-manifest.json` | Generator | Relocatable SHA-256 hashes of every verified source, `compilationSources`, `stubModules`, tracked dependencies, `proofFiles`, and managed proof artifacts, plus `integerModel` and `textProfile` identities. |

### Brownfield Workspace Scoping

- Multiple `[[modules]]` may share one `sourceRoot` as long as their explicit `sources` file sets are pairwise disjoint — allowing different files in the same directory to use different `textProfile`, `integerModel`, `stubModules`, or `-import-objc-header` settings.
- `proofRoot` overlap validation checks against each module's explicit `sources` and `compilationSources` rather than its parent `sourceRoot`, so brownfield iOS repositories can keep `Proofs/` cleanly outside Xcode target source trees.

---

## 3. Additions-Only `ProofMerge` (`workspace.swift`)

When Swift source changes, `ProofMerge.merge(generated: old, proof: currentProof, replacing: new)` preserves authored proof additions while enforcing **no weakening**:

1. **Baseline preservation check (`ProofMerge.additions`):** Every line of the previous `.dfy.gen` must appear intact and in order inside the current `.dfy`. If a hand edit deleted, commented out, or altered a generated contract, assertion, or body line, `ProofMerge` rejects the merge fail-closed rather than silently overwriting or accepting weakened obligations.
2. **Deterministic anchoring:** Authored additions between baseline lines are re-anchored into the newly rendered `.dfy.gen` using unique signature keys (`declarationKey`), empty-body slots (`emptyBody` for companion `*_ensures` lemmas), and bodyless function slots (`bodylessSlotAnchor` for imperative `*_pure` functions).
3. **Refusal on ambiguity:** If an addition's anchor disappeared or matches ambiguously in the new `.dfy.gen`, `ProofMerge` fails with a clear conflict error rather than guessing where proof text belongs.

---

## 4. Staged Verification, Atomic Planning, and Freshness

A configured `lemmaswift check` never mutates `proofRoot` before Dafny succeeds:

1. **Plan:** Read immutable snapshots of all sources, `compilationSources`, `stubModules`, dependencies, existing `.dfy.gen`/`.dfy` files, and `proofFiles`; translate and merge in memory (`planWorkspace`).
2. **Stage & Verify:** Materialize the planned module into a fresh temporary staging directory and run `dafny verify` (respecting `LEMMASWIFT_DAFNY` and `--timeout`). If Dafny reports errors, `annotateDafnyFailure` rewrites staging paths back to `proofRoot` paths and annotates each error with its enclosing Swift declaration (`enclosingSwiftFunction`).
3. **TOCTOU-Safe Commit (`commitWorkspace`):** Only after Dafny exits with zero errors does LemmaSwift re-check that no source snapshot, dependency hash, or existing output file changed on disk since planning (`unchangedSincePlanning()`), and then writes the planned artifacts and updated `proof-manifest.json`.
4. **Freshness (`lemmaswift freshness`):** Re-renders from current Swift sources and compares hashes against `proof-manifest.json` without invoking Dafny — fast enough for pre-commit and CI staleness gates. (`lemmaswift regen` writes merged artifacts without claiming verification.)

---

## 5. `//@ pure` Companion Lemmas, `*_pure` Slots, and `//@ opaque`

Executable Swift functions marked `//@ pure` can be called inside specifications. [`dafny.swift`](../tools/src/Core/dafny.swift) balances SMT automation, inductive provability, and proof stability across three mechanisms:

### 5.1 Expression-Derivable `//@ pure` Functions (Default)

When a `//@ pure` function body lowers directly to a pure logical Dafny expression (`derivedLogicalBody != nil`), LemmaSwift emits:

- a transparent `function f(...) : R by method { ... }` whose body Z3 can unfold automatically; and
- a separate companion `lemma f_ensures(...) ensures <authored postconditions> {}` rather than placing `ensures` directly on `function f`.

**Why a companion lemma?** Many postconditions on recursive or structural `//@ pure` functions require induction or case splits to prove in Dafny. Placing them in `f_ensures` lets the author supply an inductive proof body inside `.dfy` (preserved by `ProofMerge`) without blocking parsing or polluting `function f`'s body.

### 5.2 Imperative `//@ pure` Functions (`*_pure` Slot)

When a `//@ pure` function contains a `while`/`for` loop whose logical specification cannot be derived automatically, LemmaSwift emits:

- a bodyless logical slot `function f_pure(...) : R`,
- `function f(...) : R { f_pure(...) } by method { ... }` with obligation `ensures res == f_pure(...)`.

The author defines `f_pure`'s logical specification in `.dfy` below the slot anchor (preserved by `ProofMerge`), and Dafny proves that the imperative Swift loop computes `f_pure`.

### 5.3 Opaque Pure Functions (`//@ pure` + `//@ opaque`)

Large or deeply recursive `//@ pure` functions can cause Z3 quantifier/fuel blowups when every caller unfolds their body automatically. Adding `//@ opaque` alongside `//@ pure` switches emission to:

```dafny
function {:opaque} f(...) : R
  requires ...
  ensures <authored postconditions>
{
  <logical body>
} by method {
  reveal f();
  ...
}
```

- Postconditions are placed **directly on `function {:opaque} f`** (and proved once at the definition site) so callers rely on the clean contract without unfolding `f`'s implementation.
- `reveal f();` is emitted automatically inside the `by method` verification block so the imperative body proves equivalence against the hidden logical body with **zero `dafny audit` findings**.
- Authored Dafny proofs can selectively call `reveal f();` whenever they need the definition.

---

## 6. On-Demand Support Emission (`dafny-support.swift`)

Rather than emitting a monolithic prelude into every module's `__LemmaSwiftSupport.dfy`, `DafnySupportNeeds.collect` walks all datatype shapes, function signatures, contracts, and statements in the module's Verification IR and emits only the needed support models:

- `SwiftData`, `SwiftUUID`, `SwiftAnyError`, `SwiftRange`/`SwiftClosedRange`, `SwiftCharacter`, `SwiftTextIndex`,
- fixed-width integer definitions (`fixedInts`) and pure-arithmetic bitwise helpers (`bitwiseWidths`),
- `AsciiUppercased`, `AsciiLexLess`, `ParseAsciiInt`/`ParseAsciiRadix`, `SeqCompactMap`, `SeqLastIndex`, `SeqToSet`, `ReverseSeq`, `MapUnion`.

This keeps `__LemmaSwiftSupport.dfy` minimal, eliminates unused baseline proof obligations, and ensures `dafny audit` reports zero extraneous symbols.
