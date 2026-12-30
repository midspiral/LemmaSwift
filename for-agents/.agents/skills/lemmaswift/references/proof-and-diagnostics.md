# Proof Patterns & Diagnostics Reference

## Reading Failures by Stage

| Failure shape | Stage | What to do |
| --- | --- | --- |
| Standard Swift error with source caret | `swiftc` typecheck | Fix Swift types, imports, or `compilationSources` / `compilerArguments` in `lemmaswift.toml`. |
| `lemmaswift: File.swift:12:4: ...` | LemmaSwift frontend | Unsupported Swift construct or bad `//@` attachment. Check `subset-cheatsheet.md` and remove blank lines between `//@` and its target. |
| `Proofs/.../File.dfy(30,40): Error: ... [staged, not written to disk; Swift: fn]` | Dafny verification | Obligation could not be proved (real bug, missing `//@ requires` / `//@ invariant`, or missing proof step). On-disk files were not modified; run `lemmaswift regen` to inspect the generated `.dfy` line. |
| `Proof merge conflict` / `stale` | Workspace | Inspect the named `.dfy` against its `.dfy.gen` baseline and port manual additions without touching generated lines. |

## High-ROI Verification Recipes

### 1. `swiftChecked` 64-Bit Overflow Safety
- **Addition/subtraction:** Guard `amount <= limit - spent` instead of `spent + amount <= limit` so the check itself cannot overflow.
- **Division & unary negation:** Prove `divisor != 0` and exclude `Int.min / -1` and `-Int.min`.
- **Nonlinear products (`a * b`):** Z3 often cannot infer `0 <= a <= 1_000_000 && 0 <= b <= 1_000_000 ==> a * b <= 1_000_000_000_000` automatically. State the bound directly in `//@ requires` or discharge it with a small inductive helper lemma in `proofFiles`.
- **Recursive `//@ pure` array builders:** Add a cheap capacity guard (e.g. `if rest.count >= 100_000 { return rest }`) so `1 + |rest| <= Int64.max` discharges locally; prove unreachability in `proofFiles` if needed.

### 2. `//@ pure` vs `//@ opaque` Postconditions
- A plain `//@ pure` function emits its `//@ ensures` on a separate companion `lemma <name>_ensures(...)`, **not** on the Dafny `function` header—so callers do not automatically inherit `//@ ensures` from recursive pure functions.
- Add `//@ opaque` alongside `//@ pure` when you want `ensures` attached directly to the `function {:opaque}` header (zero `dafny audit` findings), or invoke `<name>_ensures(...)` explicitly in a `.dfy` proof.

### 3. `while` Loop Termination
- When lowering emits safety checks inside a `while` condition, Dafny may report `cannot prove termination`. Supply an explicit `//@ decreases <nonnegative expression>` on the loop (e.g. `//@ decreases limit - i`).

### 4. Standalone `proofFiles` for Non-Trivial Theorems
- Add `proofFiles = ["Lemmas.dfy"]` inside `[[modules]]` in `lemmaswift.toml` for reusable algebraic or inductive proofs.
- Generated `.dfy` files stay minimal and avoid merge conflicts across Swift edits.
- Both `lemmaswift check` and `dafny audit Proofs/Core/dfyconfig.toml` include all `proofFiles` automatically.

### 5. Preventing Z3 Timeouts & Warnings
- Split large multi-branch lemmas with `{:isolate_assertions}` and explicit `return;` at the end of each branch.
- Prefer index-quantified invariants (`forall k :: 0 <= k < |xs| ==> P(xs[k])`) over element membership (`forall x :: x in xs ==> P(x)`) when indexing `xs[i]`.
- Omit `(==)` on ghost lemma type parameters (`lemma Foo<T>(...)`, not `lemma Foo<T(==)>(...)`)—Dafny 4.11 treats that warning as an error.

### 6. Workspace Scoping Tips (`lemmaswift.toml`)
- **`sources` vs `compilationSources`:** Set `sources = ["Verified/"]` and `compilationSources = ["."]` to typecheck sibling unverified Swift files without translating them.
- **Multiple text profiles in one folder:** Declare two `[[modules]]` sharing `sourceRoot` with pairwise-disjoint `sources` arrays (e.g., `opaque` for models, `asciiNoCR` for ASCII parsers).
- **Third-party imports in unverified declarations:** Use `stubModules = ["ThirdParty:Stubs/ThirdParty.swift"]` for isolated typecheck stubs (verified code is mechanically blocked from touching stub symbols).
- **Sandboxed macOS agents:** If `swiftc` fails opening `/var/folders/.../ModuleCache`, run with `CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache`.
