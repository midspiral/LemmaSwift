# LemmaSwift Architecture in One Page

LemmaSwift is a single Swift executable ([`tools/Package.swift`](../tools/Package.swift), 20 files in [`tools/src/`](../tools/src/)) that translates a verified subset of Swift into Dafny, merges any hand-written helper proofs, and asks Dafny to verify the result.

---

## 1. Who Owns What

| Layer | Owns | Does *not* own |
| --- | --- | --- |
| **`swiftc` + `sourcekitdInProc`** | Parsing, scoping, overload resolution, generics, `typealias` expansion, canonical types & USRs | Verification semantics, overflow/trap models |
| **LemmaSwift (`tools/src/`)** | `//@` contracts, subset admission, Swift → IR translation, evaluation order & safety lowering, Dafny emission, workspace staging | Re-implementing Swift typechecking or proving theorems |
| **Dafny + Z3** | Discharging contracts, safety assertions, termination, and reporting trust boundaries (`dafny audit`) | Swift syntax or compiler behavior |

---

## 2. The Five-Stage Pipeline

```text
Swift sources + lemmaswift.toml
  │
  ▼  1. Frontend & Compiler Facts
  │     cli.swift, config.swift, sourcekit.swift, annotations.swift, spec.swift
  │     • Pair swiftc with loaded sourcekitd via dladdr; typecheck original Swift
  │     • Compile any stubModules to temp .swiftmodule interfaces
  │     • Attach //@ annotations by SwiftSyntax position
  │     • Synthesize shadow __lemma_* Swift helper funcs so swiftc typechecks specs
  │     • Snapshot-hash UTF-8 buffers so SourceKit byte offsets can't drift
  │     ──▶ CompilerSession + RawModule + ProofContext
  │
  ▼  2. Semantic Admission & Translation to IR
  │     extract.swift, resolve.swift, resolve-specs.swift, nominals.swift,
  │     types.swift, text.swift, expressions.swift, expressions-stdlib.swift,
  │     statements.swift, statements-switch.swift
  │     • Resolve local structs/enums & synthesized Equatable/Hashable (NominalCatalog)
  │     • Map canonical compiler types to VerificationType (types.swift)
  │     • Translate each selected func/init/property + its contracts into typed IR
  │       (closed BuiltinOp enum; fail closed on unmodeled symbols/effects)
  │     ──▶ VerificationModule (ir.swift)
  │
  ▼  3. Lowering (Execution vs. Pure Logic)
  │     transform.swift
  │     • Lower VerificationStatement / VerificationExpression into sequenced
  │       Dafny statements (ANF temporaries, left-to-right eval, value-copy mutations)
  │     • Emit runtime safety assertions (swiftChecked overflow, bounds, !, div-by-0)
  │     • Pure specs and //@ pure bodies bypass statement lowering and emit expressions
  │     ──▶ Lowered Dafny bodies
  │
  ▼  4. Dafny Emission & On-Demand Support
  │     dafny.swift, dafny-support.swift
  │     • Deterministic USR → Dafny identifier allocation (DafnyNameAllocator)
  │     • Scan IR for used primitives/types (DafnySupportNeeds) and emit only the
  │       needed models into __LemmaSwiftSupport.dfy
  │     • Render <Module>.dfy.gen
  │     ──▶ .dfy.gen + __LemmaSwiftSupport.dfy
  │
  ▼  5. Workspace Merge, Staging & Verification
        workspace.swift
        • Merge authored additions from existing .dfy onto fresh .dfy.gen (ProofMerge)
        • Stage generated + merged + companion proofFiles in a temp directory
        • Run `dafny verify` in staging; commit files + proof-manifest.json only on pass
```

---

## 3. The Three Core Design Ideas

1. **Compiler-Checked Specifications ([`spec.swift`](../tools/src/spec.swift), [`resolve-specs.swift`](../tools/src/resolve-specs.swift)):**
   Instead of maintaining a second typechecker for `//@ requires` / `ensures` / `invariant` / `assert`, LemmaSwift rewrites proof operators (`==>`, `<==>`, `\result`, `\old`, `forall`, `exists`) into ordinary Swift helper functions placed inside the exact enclosing type/function scope, then asks `swiftc` + SourceKit to typecheck them.
2. **Typed Verification IR ([`ir.swift`](../tools/src/ir.swift)):**
   All modeled primitives, integer ops, strings, `Data`, collections, ranges, and `Result` operations lower to a closed `enum BuiltinOp` and `VerificationType`. That separates *understanding Swift* (stage 2) from *emitting Dafny* (stages 3–4).
3. **Fresh Rendering + Additions-Only Proofs ([`workspace.swift`](../tools/src/workspace.swift)):**
   `.dfy.gen` is always regenerated from Swift. Hand-written proof hints live in `.dfy` (or standalone `proofFiles`), merged on top of `.dfy.gen`, verified in an isolated staging dir, and tracked by SHA-256 hashes in `proof-manifest.json`.

---

## 4. Where the Current Seams Leak

Most open issues in [`Docs/ISSUES.md`](ISSUES.md) come from **three places where stage boundaries currently blur**:

- **Stage 2 peeking at syntax instead of compiler facts** (*SI-01, SI-03, SI-20*): `nominals.swift`, `extract.swift`, and `stubModules` validation still inspect raw `SwiftSyntax` in a few spots (extension target names, `"Equatable"`/`"Hashable"` spelling), which breaks around `#if`, `typealias`, and protocol extensions.
- **Stage 3/4 still overlapping on collection closures and nested paths** (*SI-05, SI-12*): `dafny.swift`'s `DafnyContext.expression` is now pure/mathematical only (`.matched` and all `while` conditions lower uniformly through `DafnyLowering`), but collection-closure bodies still render inline via `DafnyContext.expression` (skipping `swiftChecked` checks) and some nested path mutations still evaluate subexpressions more than once.
- **Stage 5 trusting text diffs & skipping `dafny audit`** (*SI-22, SI-23*): `ProofMerge` checks line subsequences rather than Dafny structure, and `check` runs `dafny verify` without `dafny audit`, leaving authored `.dfy` edits and `proofFiles` under-checked.

---

## 5. Where to Read Deeper

- **Exact file inventory:** [`CODEBASE_MAP.md`](CODEBASE_MAP.md)
- **What Swift is accepted:** [`SUBSET.md`](SUBSET.md) and [`ANNOTATIONS.md`](ANNOTATIONS.md)
- **Known soundness gaps & trust boundaries:** [`ISSUES.md`](ISSUES.md)
- **Full test gate:** [`tools/check.sh`](../tools/check.sh) (22 shell test suites; no `swift test` target yet)
