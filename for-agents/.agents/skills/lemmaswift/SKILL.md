---
name: lemmaswift
description: >-
  Write, verify, and maintain formally verified Swift code with LemmaSwift and
  Dafny 4.11. Use when adding or modifying //@ contracts, designing verified
  Core value types, configuring lemmaswift.toml, running lemmaswift
  check/regen/freshness or dafny audit, authoring .dfy proof additions, or
  diagnosing LemmaSwift translation and Dafny verification failures.
---

# LemmaSwift Verification Workflow

LemmaSwift translates a strict Value-Semantics Core of Swift (annotated with `//@` comments) to Dafny 4.11 via `swiftc` + SourceKit. Unsupported Swift is rejected fail-closed rather than approximated.

## 1. Design Verified Code Cleanly

- Keep verified logic in pure value types (`struct`, `enum`), free functions, initializers (`init` / `init?`), `mutating` methods, verified computed properties, and typed/untyped `throws`.
- Keep UI frameworks (SwiftUI/UIKit), `actor`/`class` mutable state, floating point (`Double`), and serialization I/O (`JSONDecoder`, disk/network) outside verified declarations.
- **Never weaken Swift safety for a proof:** `//@ requires` only protects verified callers. Keep storage `private(set)` / `private` where appropriate and validate inputs from UI or JSON through throwing/failable Swift constructors before entering verified methods.
- Consult [references/subset-cheatsheet.md](./references/subset-cheatsheet.md) before designing complex verified types or whenever `lemmaswift` rejects a Swift construct.

## 2. Writing `//@` Contracts

Place annotations immediately above a declaration or loop (or as an uninterrupted prefix at the start of its body) with **no blank line** separating them from the target.

- **Declaration directives:** `//@ verify`, `//@ pure` (callable from contracts), `//@ opaque` (pairs with `//@ pure`; puts `ensures` directly on the Dafny function header while hiding the body), `//@ requires <expr>`, `//@ ensures <expr>`, `//@ decreases <expr>`, `//@ type <name|\result> int|nat`, `//@ contract <prose>`.
- **Loop & statement directives:** `//@ invariant <expr>`, `//@ decreases <expr>`, `//@ assert <expr>`, `//@ ghost let x = <expr>`, `//@ ghost x = <expr>`.
- **Trusted boundaries (explicit user approval required):** `//@ extern`, `//@ extern opaque(...)`, `//@ assume`, `//@ assume_final`. Every one is surfaced by `dafny audit`.
- **Specification dialect:**
  - Arithmetic in contracts is mathematical (even under `swiftChecked`).
  - `==>` implies, `<==>` iff (right-associative); write separate `//@ requires` / `//@ ensures` lines for independent clauses.
  - `\result` names the return value in `ensures` (for throwing functions, `\result` has type `Result<T, E>` or `Result<T, any Error>`).
  - `\old(expr)` evaluates against pre-state `self` in `mutating` methods.
  - `\index` is the zero-based iteration count inside `for x in seq` invariants/assertions.
  - `forall(i, body)` / `exists(i, body)` quantify over `int` (or `nat` via `forall(i: nat, ...)`).
  - `perm(a, b)` states multiset permutation; `.length` aliases `.count`.
  - An exhaustive `switch` may be the entire clause expression (single-line clause; multi-line `//@` continuation is not supported).

## 3. The Proof Loop

1. **Translate and verify:**
   ```sh
   lemmaswift check
   ```
   *(If running in a restricted macOS sandbox where `/var/folders/.../ModuleCache` is blocked, prefix commands with `CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache`.)*
   - On success, LemmaSwift updates `Proofs/` and `Proofs/proof-manifest.json`.
   - On failure, on-disk proof files are **not** overwritten; diagnostics cite `[staged, not written to disk; Swift: <owner>]` and inline the failing Dafny line.

2. **Add proof hints or helper lemmas (only when Dafny cannot close a valid obligation):**
   - Run `lemmaswift regen` (or `lemmaswift check --emit-only`) to materialize updated `.dfy.gen` and `.dfy` files without running Dafny.
   - Add assertions/lemmas **only** in `.dfy` (never touch `.dfy.gen`, and never edit, delete, or reorder generated lines), **or** put multi-function theorems in a standalone file registered via `proofFiles = ["Lemmas.dfy"]` in `lemmaswift.toml`.
   - Re-run `lemmaswift check`.

3. **Run the final audit & freshness gate:**
   ```sh
   lemmaswift freshness
   dafny audit Proofs/Core/dfyconfig.toml
   ```
   - `freshness` must pass.
   - `dafny audit` must report `0 findings` unless the user explicitly approved an `//@ extern` or `//@ assume` boundary.

## 4. Non-Negotiable Rules

- Never edit `*.dfy.gen`.
- Never delete or overwrite authored `.dfy` proofs to resolve a regeneration merge conflict—port the proof additions cleanly.
- Never insert `{:axiom}`, `assume`, `expect`, or `{:verify false}` into `.dfy` files (the additions-only validator rejects them).
- Never silence a real overflow or precondition bug by switching `integerModel` to `"mathematical"` without explicit user approval.

## 5. References

- [references/subset-cheatsheet.md](./references/subset-cheatsheet.md) — supported types, expressions, closures, text profiles, and workarounds for unsupported Swift constructs.
- [references/proof-and-diagnostics.md](./references/proof-and-diagnostics.md) — interpreting diagnostics, `swiftChecked` / `//@ pure` / `while`-loop recipes, Z3 timeout fixes, and brownfield workspace config.
