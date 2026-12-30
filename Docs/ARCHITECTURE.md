# Architecture

LemmaSwift (`lemmaswift`) is a single-target Swift 6 verifier ([`tools/Package.swift`](../tools/Package.swift)) that translates annotated Swift value-semantics code into Dafny 4.11 proof obligations. All production code lives in 23 Swift files across five dependency layers under [`tools/src/`](../tools/src), delegating Swift parsing and static semantics to the official Apple Swift toolchain and deductive verification and axiom auditing to Dafny and Z3.

For the formal proof claim and trust model, see [SEMANTICS.md](SEMANTICS.md). For subsystem design rationales, see [DESIGN.md](DESIGN.md). For supported Swift syntax and specification directives, see [SUBSET.md](SUBSET.md) and [ANNOTATIONS.md](ANNOTATIONS.md).

- **[System Boundaries](#system-boundaries)** — Ownership split across the Swift toolchain, LemmaSwift, and Dafny/Z3, plus core soundness invariants.
- **[Pipeline](#pipeline)** — End-to-end 5-stage flow from Swift sources and `lemmaswift.toml` to verified proofs and `proof-manifest.json`.
- **[Codebase Map](#codebase-map)** — File-by-file reference for all 23 Swift files under `tools/src/`.
- **[Diagnostics](#diagnostics)** — Interpreting compiler, frontend, `<name>_pure` slot, and staged Dafny verification/audit errors.
- **[Building and Testing](#building-and-testing)** — `swift build` commands, environment variables, and the 23 suites in `tools/check.sh`.

---

## System Boundaries

LemmaSwift separates authority across three layers so it never re-implements Swift typechecking or introduces hidden axioms:

| Layer | Components | Authority |
| --- | --- | --- |
| **1. Official Swift Toolchain** | `SwiftParser`, `SwiftSyntax`, `SwiftOperators` (`603.0.2`), `swiftc`, and in-process `sourcekitdInProc` paired via `dladdr` | Parsing, operator folding, name lookup, overload selection, generic specialization, `swiftc -typecheck` validation, SILGen protocol witness tables (`-emit-silgen`), and UTF-8 offset-keyed declaration USRs and canonical expression/variable types. |
| **2. LemmaSwift Translator** | 23 Swift files in [`tools/src/`](../tools/src) (`Core/` -> `Trust/` -> `Compiler/` -> `Frontend/` -> `CLI/`) plus [`tools/sourcekit/`](../tools/sourcekit) | `lemmaswift.toml` workspaces, `//@` directive rewriting into shadow Swift helpers, fail-closed subset and witness admission, typed Verification IR (121 `BuiltinOp`s), executable and logical Dafny emission, on-demand axiom-free `__LemmaSwiftSupport.dfy`, additions-only proof merging/lexing, and manifest freshness. |
| **3. Dafny & Z3 Verifier** | `dafny verify` and `dafny audit` (Dafny 4.11 + Z3) | Proving contracts, loop invariants, termination (`decreases`), datatype inhabitation, `function ... by method` equivalence, and arithmetic/bounds safety (`allow-warnings = false`), plus enumerating every `{:axiom}` and `assume {:axiom}` construct via `dafny audit`. |

Three invariants hold at every boundary:

- **Runtime toolchain pairing (`dladdr`):** `SwiftCompiler.executable()` locates the loaded `sourcekitd_initialize` symbol at runtime via `dladdr` and invokes `bin/swiftc` from that exact toolchain directory, preventing ABI or SDK drift between `swiftc` on `PATH` and `sourcekitdInProc`. `SwiftCompiler.validateIntegerTarget` also checks `swiftc -print-target-info` for a 64-bit `Int` target.
- **Immutable UTF-8 source snapshots:** SourceKit queries index expressions by UTF-8 byte offset. `CompilerSession` records raw file snapshots before opening SourceKit and re-checks `validateSnapshot()` across queries so concurrent disk edits fail closed instead of misaligning bindings.
- **Fail-closed semantic authority:** Missing SourceKit types or USRs raise a located `TranslationError` with no spelling-based fallback. Conversely, Swift typechecking alone never admits a construct: every resolved declaration, operator, initializer, witness, and stdlib call must match an explicit modeled rule.

---

## Pipeline

```text
Swift sources + lemmaswift.toml (+ compilationSources + stubModules)
  │
  ├── Stage 1: CompilerSession & SpecificationSource
  │     //@ attachment, stubModules compilation, swiftc -typecheck,
  │     shadow __lemma_* specification helpers, SourceKit USR/type indexing,
  │     and on-demand SILGen protocol witness extraction
  │
  ├── Stage 2: Nominal Modeling & Verification IR
  │     NominalCatalog/NominalModels, stubModules isolation, ProofContext remap,
  │     and Swift-to-IR lowering (VerificationFunction + 121 BuiltinOps)
  │
  ├── Stage 3: Pre-Emission IR Gate & DafnyLowering
  │     validateVerificationFunctions invariants and statement-ordered ANF lowering
  │     (checked arithmetic, closure safety blocks, SwiftTextOrigin provenance)
  │
  ├── Stage 4: Logical Emission & On-Demand Support
  │     USR-keyed DafnyNameAllocator, contract/function emission,
  │     and zero-axiom __LemmaSwiftSupport.dfy tailored via DafnySupportNeeds
  │
  └── Stage 5: ProofMerge, ProofAdditions Gate, Staged Verify + Audit, & Commit
        Three-way .dfy.gen -> .dfy merge, static Dafny lexer gate, parallel staged
        dafny verify + 1-to-1 dafny audit reconciliation, and proof-manifest.json commit
```

### Stage 1: `CompilerSession` and `SpecificationSource`

- **Workspace & stub preparation:** `WorkspaceConfiguration` resolves `sources` and `compilationSources` from `lemmaswift.toml`, validates allowlisted `compilerArguments`, and compiles any `stubModules` (`ModuleName:relative/path/Stub.swift`) into isolated `.swiftmodule`s after verifying they do not extend modeled `Swift` or `Foundation` types.
- **Directive attachment & base typecheck:** `extractModule` folds operators via `SwiftOperators` and attaches `//@` directives from token trivia (`SourceAnnotations`), rejecting misplaced or orphan directives. `SwiftCompiler.typecheck` validates the original module sources plus temporary conformance probes for `//@ extern opaque(...)` types and `//@ extern` error initializers.
- **Shadow specification helpers & compiler queries:** `SpecificationSource` rewrites `//@` clauses (`==>`, `<==>`, `\result`, `\old(...)`, `\index`, `forall`, `exists`, `perm`) into shadow `__lemma_<UUID>_*` Swift helper functions and combined body clones inside matching nominal/extension scopes (`NestedTypeScopeTable`), blanking `private` on nested owners in place so byte offsets stay unchanged. `CompilerSession` indexes USRs and canonical expression/variable types via `sourcekitdInProc`, while `SwiftCompiler.emitWitnessTableEvidence` lazily extracts `-emit-silgen` witness tables on demand.

### Stage 2: Nominal Modeling and `VerificationFunction` / `BuiltinOp` IR

- **Nominal models & stub isolation:** `NominalCatalog` and `NominalModels` build reachable `VerificationDatatype` and `VerificationOpaqueType` descriptions by compiler USR, audit `Equatable`/`Hashable`/`RawRepresentable`/`Comparable` witnesses against SILGen evidence, and confirm that verified signatures, bodies, specs, and modeled fields reference no unapproved `stubModules` symbols or types.
- **Contract & body translation:** Callable signatures resolve generic constraints, extension same-type substitutions, result-type probes, default arguments, and `//@ extern` parameter classifications (including the compiler-typed allowlist for ignored diagnostic arguments and omitted defaults). `ProofContext` maps shadow helper USRs, `\result`, and offset-keyed `//@ ghost` bindings back to source declarations, and `ExpressionTranslator` lowers contracts and bodies into `VerificationFunction` IR using the 121-case `BuiltinOp` enum, single-evaluation `.optionalMatch`/`.matched` nodes, left-to-right `evalInOrder` combinators, and unified per-field initializer lowering (`lowerInitializerBody`).

### Stage 3: Pre-Emission Validation and `DafnyLowering`

- **Core IR validation:** `validateVerificationFunctions` checks every `VerificationFunction` and `VerificationDatatype` before emission: enforcing `BuiltinDescriptor` arities, `TextProfile` (`asciiNoCR` vs. `opaque`) admissibility, specification-only and nondeterministic placement rules, constructor `fieldOrder` permutations, function-local `String.Index` isolation, `throw`/`try` scope bounds, and synthetic `#...` binder closure.
- **Executable lowering (`DafnyLowering`):** `transform.swift` lowers imperative IR into sequential Dafny statements for `method` and `by method` bodies — materializing left-to-right temporaries and short-circuit branches, checked integer and `BuiltinOp.executablePreconditions` assertions, quantified `forall ... ensures true` safety blocks for pure inline collection closures, copy-in/copy-out value mutations, `SwiftResult<T, E>` / labeled `do`/`catch` error flow, and monotonic `SwiftTextOrigin` provenance counters.

### Stage 4: Dafny Emission and On-Demand `__LemmaSwiftSupport.dfy`

- **Deterministic naming & logical rendering:** `DafnyNameAllocator` maps compiler USRs, type parameters, datatype fields, and companion symbols (`_pure`, `_ensures`, `_assume_final`) to collision-free, keyword-escaped Dafny identifiers with independent per-prefix counters (`res0`, `tmp1`, `q0`). Contracts render in mathematical integer arithmetic; transparent `//@ pure` functions emit `function ... by method` plus `<name>_ensures` lemmas (or a bodyless `<name>_pure` slot when the body contains loops, `mutating` calls, or `do`/`catch`), while `//@ pure //@ opaque` emits `function {:opaque}` with header `ensures` and `reveal <name>();` inside `by method`.
- **On-demand support library:** `DafnySupportNeeds` inspects reachable types, expressions, and `BuiltinDescriptor.support` flags across the module to emit `__LemmaSwiftSupport.dfy` (inlined in direct-file mode, separate file in workspaces) containing only required helpers and datatypes, with zero hidden axioms.

### Stage 5: Staged `ProofMerge`, `ProofAdditions` Gate, `dafny verify` + `dafny audit`, and Commit

- **Three-way `ProofMerge` & `ProofAdditions` gate:** In workspaces, `ProofMerge.merge` carries authored proof hints from existing `.dfy` files onto newly rendered `.dfy.gen` baselines via line-diff anchors, `_ensures` empty-body anchors, and `_pure` bodyless-slot anchors, rejecting any edited/deleted/reordered baseline line, hand-edited `__LemmaSwiftSupport.dfy`, or ambiguous anchor. `ProofAdditions.validate` lexes Dafny tokens across every merged `.dfy` and standalone `proofFiles` entry to ensure baseline token streams are unaltered and no verification-bypass attributes, unproved assumptions, `include` directives, header `requires` additions, or body control-flow/assignment mutations were added.
- **Parallel staged verification, audit, & atomic commit:** For `lemmaswift check` (without `--emit-only`), `verifyWorkspaceModules` stages `.dfy` files and `dfyconfig.toml` (`allow-warnings = false`, `unicode-char = true`) into temporary directories in parallel, runs `dafny verify` (`120`s default workspace timeout; `30`s direct-file), and runs `dafny audit` (`auditStagedModule`) requiring every reported axiom/assumption finding to match a generated `{:axiom}` or `assume {:axiom}` line in `.dfy.gen` 1-to-1. Only after every selected module passes does `commitWorkspace` re-verify input snapshots, atomically write `.dfy.gen`, `.dfy`, and `dfyconfig.toml`, and write `proof-manifest.json` last.

---

## Codebase Map

All 23 production Swift files compile into the single `LemmaSwiftTools` executable target in [`tools/Package.swift`](../tools/Package.swift), bridged to SourceKit C APIs via [`tools/sourcekit/sourcekit.h`](../tools/sourcekit/sourcekit.h) and [`tools/sourcekit/module.modulemap`](../tools/sourcekit/module.modulemap). Dependencies flow strictly upward: `Core/` -> `Trust/` -> `Compiler/` -> `Frontend/` -> `CLI/`.

### `Core/` — Verification IR, Builtin Contracts, Lowering, and Dafny Backend (6 files)

| File | Responsibility |
| --- | --- |
| [`tools/src/Core/ir.swift`](../tools/src/Core/ir.swift) | `VerificationType`, `FixedIntKind`, `OpaqueCapability`, the 121-case `BuiltinOp` enum, `RawModule` records, `VerificationFunction` / `VerificationExpression` / `VerificationStatement` IR nodes and walkers, `ProfileTimer`, and `SourceSpan` / `TranslationError`. |
| [`tools/src/Core/builtins.swift`](../tools/src/Core/builtins.swift) | Exhaustive `BuiltinDescriptor` metadata and `executablePreconditions` for all 121 `BuiltinOp` cases, plus pre-emission `validateVerificationFunctions` IR invariant checks. |
| [`tools/src/Core/text.swift`](../tools/src/Core/text.swift) | `TextProfile` (`asciiNoCR` and `opaque`), string-literal validation and NFC normalization, capability gating, Dafny literal chunking/escaping, text `BuiltinOp` rendering, and `SwiftText` / `SwiftCharacter` support emission. |
| [`tools/src/Core/transform.swift`](../tools/src/Core/transform.swift) | `DafnyLowering`: ANF statement lowering, short-circuit Booleans, checked arithmetic and builtin safety assertions, closure safety blocks, `do`/`catch` and `try` propagation, copy-in/copy-out path updates, and `SwiftTextOrigin` tracking. |
| [`tools/src/Core/dafny.swift`](../tools/src/Core/dafny.swift) | `DafnyContext`, `DafnyNameAllocator` USR-to-Dafny naming, structural `validity` predicates, logical expression rendering, `lowerPureExpression` and `derivedLogicalBody`, declaration emission, and `runDafnyProcess` / `verifyDafny`. |
| [`tools/src/Core/dafny-support.swift`](../tools/src/Core/dafny-support.swift) | `DafnySupportNeeds` analysis and on-demand axiom-free `__LemmaSwiftSupport.dfy` emission (sequences, `Option`, `SwiftResult`, ASCII parsers, `SwiftTextIndex`, `SwiftData`, `SwiftUUID`, fixed-width/bitwise helpers, nominal datatypes, and `swiftChecked` types). |

### `Trust/` — Proof-Additions Gate and Workspace Governance (2 files)

| File | Responsibility |
| --- | --- |
| [`tools/src/Trust/proof_additions.swift`](../tools/src/Trust/proof_additions.swift) | Full Dafny lexer (`ProofAdditions.lex`) and additions-only validator enforcing token-exact preservation of `.dfy.gen` lines and rejecting bypass attributes, unproved assumptions, `include`s, `\r` breaks, header `requires`, and body-altering edits. |
| [`tools/src/Trust/workspace.swift`](../tools/src/Trust/workspace.swift) | Workspace source/dependency discovery, SHA-256 hashing, three-way `ProofMerge`, `dfyconfig.toml` and `proof-manifest.json` planning, parallel staged `dafny verify` + 1-to-1 `dafny audit` reconciliation, failure annotation, and atomic commits. |

### `Compiler/` — Toolchain Pairing, SourceKit Sessions, and Specification Synthesis (4 files)

| File | Responsibility |
| --- | --- |
| [`tools/src/Compiler/sourcekit.swift`](../tools/src/Compiler/sourcekit.swift) | `dladdr`-paired `SwiftCompiler` (`-typecheck`, 64-bit target validation, `-emit-silgen` `WitnessTableEvidence` parser, `-emit-module` stub builder, allowlisted flags), snapshot-checked `CompilerSession`, in-process `SourceKitRequest`, and `CompilerBindings`. |
| [`tools/src/Compiler/annotations.swift`](../tools/src/Compiler/annotations.swift) | `SourceAnnotations` and `AnnotationScanner`: reads `//@` trivia, enforces standalone-line and syntax attachment rules across declarations, loops, statements, and braces, validates directive combinations, and rejects orphan annotations. |
| [`tools/src/Compiler/spec.swift`](../tools/src/Compiler/spec.swift) | `parseSwiftSyntax` operator folding and `parseSpecification` proof-dialect rewriting (`==>`, `<==>`, `\result`, `\old`, `\index`, `forall`, `exists`, `perm`) into compiler-checkable Swift expressions. |
| [`tools/src/Compiler/resolve-specs.swift`](../tools/src/Compiler/resolve-specs.swift) | `NestedTypeScopeTable`, `SpecificationSource` shadow helper and combined-body synthesis, `ProofContext` remapping of helper USRs, `\result`, and offset-keyed `//@ ghost` variables back to source bindings, and `//@ type` `int`/`nat` refinements. |

### `Frontend/` — Declaration Selection, Nominal Catalog, and Swift-to-IR Translation (8 files)

| File | Responsibility |
| --- | --- |
| [`tools/src/Frontend/extract.swift`](../tools/src/Frontend/extract.swift) | Selects `//@ verify` and `//@ extern` callables, `//@ extern opaque(...)` types, and unselected `//@ contract` items into `RawModule`, enforcing modifier, owner (including stateless classes and `//@ assume_final`), and unsupported-syntax rules. |
| [`tools/src/Frontend/nominals.swift`](../tools/src/Frontend/nominals.swift) | `NominalCatalog` and `NominalShape`: indexes compiler-bound structs, enums, extensions, `typealias`es, and explicit witnesses; validates stored fields, enum cases/raw types, benign attributes, and memberwise `NominalConstruction`. |
| [`tools/src/Frontend/types.swift`](../tools/src/Frontend/types.swift) | Maps compiler type spellings and associated member types into `VerificationType`, builds on-demand `NominalModels` datatypes and opaque types, and runs `verifyStructuralWitness` / `verifyComparableDefaultWitnesses` against SILGen evidence. |
| [`tools/src/Frontend/resolve.swift`](../tools/src/Frontend/resolve.swift) | Coordinates `translateSource` and `translateModule`: compiles and isolates `stubModules`, runs conformance probes, resolves `FunctionSignature`s, constrained extensions, and `//@ extern` parameter specs, and lowers struct/enum/`Data` initializers (`lowerInitializerBody`). |
| [`tools/src/Frontend/expressions.swift`](../tools/src/Frontend/expressions.swift) | Core `ExpressionTranslator`: references, verified calls, default arguments, struct/enum/raw-value construction, `Optional` wrapping/chaining/coalescing, subscripts/slices, literals, quantifiers, `\old(...)`, `if` expressions, and `Equatable`/`Comparable` operators. |
| [`tools/src/Frontend/expressions-stdlib.swift`](../tools/src/Frontend/expressions-stdlib.swift) | Evaluation-preserving stdlib combinators (`MatchedMemberCall`, `evalInOrder`, `emitBuiltin`, `withOrderedClosedRange`), integer/range/`Data`/`String`/collection/closure/`try`/`Result` translation, and the ignored `//@ extern` argument allowlist. |
| [`tools/src/Frontend/statements.swift`](../tools/src/Frontend/statements.swift) | Local bindings, tuple destructuring, IIFEs, non-capturing local functions, `guard`/`if`, `while` and `for ... in` loops (`reversed()`, `zip`, `\index`), `do`/`catch`, path/collection mutations, compound assignments, `self.init`, runtime asserts, and `reduce`/`forEach`. |
| [`tools/src/Frontend/statements-switch.swift`](../tools/src/Frontend/statements-switch.swift) | Exhaustive `switch` statements and specification/closure `switch` expressions across modeled enums, `Optional`, `Result`, 2-to-4 element tuples, and scalar/struct/opaque constants and integer ranges, including `fallthrough` and tail `break`. |

### `CLI/` — Command Dispatch, Configuration, and Extract Export (3 files)

| File | Responsibility |
| --- | --- |
| [`tools/src/CLI/cli.swift`](../tools/src/CLI/cli.swift) | `LemmaSwiftCLI` `@main` entry point: dispatches `bindings`, `extract`, `gen`, `check`, `regen`, `freshness`, `proof-paths`, `version`, and `help`, enforces exclusive `--output` creation, and prints top-level `lemmaswift:` stderr errors. |
| [`tools/src/CLI/config.swift`](../tools/src/CLI/config.swift) | Parses `lemmaswift.toml` (`version = 1` and `[[modules]]`), validates disjoint proof roots, non-overlapping module sources, safe relative paths, and `stubModules` entries, discovers ancestor configs, and resolves `proof-manifest.json`. |
| [`tools/src/CLI/extract-export.swift`](../tools/src/CLI/extract-export.swift) | Encodes `lemmaswift extract <source.swift>` JSON schema v1 output with disambiguated callable IDs, body-free signatures, owners, generic parameters, contract clauses, type refinements, and unselected `//@ contract` items. |

---

## Diagnostics

Every failed CLI command exits with status `1`, leaves target output and workspace proof files untouched, and writes an error to `stderr` prefixed with `lemmaswift: ` (only raw in-process SourceKit `stderr` diagnostics on shadow helpers appear without that prefix):

| Pipeline Stage | `stderr` Format | What Stopped and How to Inspect |
| --- | --- | --- |
| **1. Swift Compiler (`swiftc`)** | `lemmaswift: <path>:<line>:<col>: error: <message>` (with source line and `^` caret; prefixed with `Failed to compile stub module '<M>':` or conformance-probe context when applicable) | Original Swift sources, `stubModules`, or `//@ extern` conformance probes failed `swiftc -typecheck`, or `compilerArguments` / 64-bit target validation failed. Check imports, SDK/target flags in `lemmaswift.toml`, and Swift type errors. |
| **2. LemmaSwift Frontend & IR** | `lemmaswift: <file>:<line>:<column>: <message>` (or `lemmaswift: <message>`) | Directive placement, subset admission, missing SourceKit bindings, witness verification, or Core IR validation failed. Check [SUBSET.md](SUBSET.md) and [ANNOTATIONS.md](ANNOTATIONS.md), or inspect raw facts with `lemmaswift extract` and `lemmaswift bindings`. |
| **3. Proof Workspace & Gate** | `lemmaswift: Disallowed proof additions in <file>:` or `lemmaswift: Proof merge conflict in '<file>'...` | Authored `.dfy` edits modified/deleted a `.dfy.gen` baseline line, hit an ambiguous regeneration anchor, violated `ProofAdditions` token rules, or left the workspace stale under `freshness`. |
| **4. Dafny Verify & Audit** | `lemmaswift: Dafny rejected module '<M>':` or `lemmaswift: Dafny audit rejected module '<M>'...` | A contract, overflow/bounds check, termination metric, or `dafny audit` axiom check failed in staged verification. Inspect the attributed `[Swift: <owner>]` declaration and inlined staged Dafny snippet. |

### LemmaSwift Located Diagnostics and Specification Re-Anchoring

Frontend and IR errors use `TranslationError` ([`tools/src/Core/ir.swift`](../tools/src/Core/ir.swift)). When raised while visiting a `SwiftSyntax` node or `SourceAnnotation`, `locating(_:file:_:)` attaches a 1-based `SourceSpan` (`file:line:column`):

```text
lemmaswift: Sources/Core/Item.swift:12:14: Record access requires a compiler-bound stored field; computed properties must be annotated //@ verify
```

LemmaSwift emits descriptive messages and does not use numeric diagnostic codes. File-, CLI-, and workspace-level errors omit `file:line:column:` (for example, `lemmaswift: Proof workspace is stale:`).

Because `//@` specifications are typechecked inside synthesized `__lemma_<UUID>_*` helpers in `SpecificationSource`, `ExpressionTranslator` suppresses shadow-file spans while `inSpecification` is active, and `ProofContext` ([`tools/src/Compiler/resolve-specs.swift`](../tools/src/Compiler/resolve-specs.swift)) re-anchors any `TranslationError` or `SwiftCompilerError` onto the originating `//@` directive's line and start column in the real Swift source file. If a specification expression contains a Swift type error (such as an unbound identifier or non-`Bool` expression in `//@ ensures`), in-process SourceKit writes the raw compiler diagnostic on the temporary `__lemma_<UUID>_*` helper to `stderr`, followed by LemmaSwift's re-anchored diagnostic on your `//@` line:

```text
lemmaswift: Sources/Core/Item.swift:8:3: Missing compiler type at byte 1473: missingName
```

### Imperative `//@ pure` Functions and Unfilled `<name>_pure` Slots

When a `//@ pure` function has an expression-derivable body (assignments, branches, exhaustive switches, `Optional` matches, pure local updates, or `try` propagation), `derivedLogicalBody` ([`tools/src/Core/dafny.swift`](../tools/src/Core/dafny.swift)) automatically synthesizes its logical Dafny expression.

When a `//@ pure` function uses imperative constructs without a closed-form derivation (`while` or `for` loops, `reduce`, `forEach`, `mutating` calls, `do`/`catch`, or reachable `fatalError`), LemmaSwift emits a delegation to a bodyless companion `<name>_pure` slot:

```dafny
function sumTo(n: SwiftInt): SwiftInt
  requires (-9223372036854775808 <= n <= 9223372036854775807)
{
  sumTo_pure(n)
}
by method {
  ...
}

function sumTo_pure(n: SwiftInt): SwiftInt
  requires (-9223372036854775808 <= n <= 9223372036854775807)
```

Until `<name>_pure` has a `{ ... }` body in `.dfy`, it remains uninterpreted and `lemmaswift check` fails in Dafny with `Error: a postcondition could not be proved on this return path` pointing to `by method {` (and `ProofAdditions` / `dafny audit` reject unproved bodyless additions). To complete the proof:

1. Run `lemmaswift check --emit-only` (or `lemmaswift regen`) to write `.dfy.gen` and `.dfy` under `proofRoot`.
2. Add `{ <logical-expression> }` below `function <name>_pure(...)` in `.dfy` (`ProofMerge.bodylessSlotAnchor` preserves it across regenerations) and supply any loop invariants needed inside `by method`.
3. Re-run `lemmaswift check`.

### Staged Dafny Verification and Audit Failure Mapping

Direct single-file runs (`lemmaswift check Foo.swift`) report Dafny locations in a temporary `verification.dfy`; run `lemmaswift gen Foo.swift` to inspect the emitted Dafny.

Configured workspace runs (`lemmaswift check --config lemmaswift.toml`) verify and audit in a temporary staging directory before touching disk. On failure, `annotateDafnyFailure` ([`tools/src/Trust/workspace.swift`](../tools/src/Trust/workspace.swift)) rewrites staging paths back to `<proofRoot>/<relative>.dfy(line,col)`, scans upward for the nearest `// Swift: <declaration>` comment to attach `[Swift: <owner>]`, tags unwritten modified files with `staged, not written to disk`, and inlines the failing staged Dafny line:

```text
lemmaswift: Dafny rejected module 'SearchCore':
Proofs/SearchCore/BinarySearch.dfy(30,40): Error: assertion might not hold [staged, not written to disk; Swift: binarySearch]
    > 30 | assert -9223372036854775808 <= tmp3 <= 9223372036854775807;

Dafny program verifier finished with 3 verified, 1 error
Note: on-disk proof files under 'Proofs/SearchCore' were not updated because verification failed; run 'lemmaswift check --emit-only' (or 'lemmaswift regen') to write the updated .dfy files before inspecting or editing proof hints.
```

If `dafny verify` passes but `dafny audit` reports an `{:axiom}` or `assume {:axiom}` not matching a generated trust line in `.dfy.gen`, `auditStagedModule` aborts before commit with `lemmaswift: Dafny audit rejected module '<name>' with unauthorized trust assumption(s):` and lists each `<proofRoot>/<file>.dfy(line,col)` finding.

---

## Building and Testing

### Prerequisites

- **Platform & Swift toolchain:** macOS 14+ with a Swift 6 toolchain containing `sourcekitdInProc.framework` (selected via `xcode-select` or `SWIFT_EXEC`). `SwiftSyntax` is pinned to exact version `603.0.2` in [`tools/Package.swift`](../tools/Package.swift).
- **Verifier & test tools:** Dafny `4.11` (with bundled Z3) on `PATH` or via `LEMMASWIFT_DAFNY`, plus `bash` and `jq` for shell test suites (`node`/`npm` or `LSC` is additionally used by `test-pairs.sh`).

### Build Commands

```sh
# Debug build (outputs tools/.build/debug/lemmaswift)
swift build --package-path tools
swift build --package-path tools --show-bin-path

# Release build (outputs tools/.build/release/lemmaswift)
swift build --package-path tools -c release
swift build --package-path tools -c release --show-bin-path
```

### Environment Variables

| Variable | Consumed By | Effect |
| --- | --- | --- |
| `SWIFT_EXEC` | [`tools/Package.swift`](../tools/Package.swift), [`tools/run-swift-test.sh`](../tools/run-swift-test.sh), [`tools/test-conformance.sh`](../tools/test-conformance.sh), [`tools/test-tutorial.sh`](../tools/test-tutorial.sh) | Selects `swiftc` during package build and test-harness compilation so `sourcekitdInProc` links against `<toolchain>/lib` (defaults to `xcrun --find swiftc` on macOS or `which swiftc` elsewhere). At runtime, `lemmaswift` pairs `swiftc` from the loaded `sourcekitdInProc` path via `dladdr`. |
| `LEMMASWIFT_DAFNY` | [`tools/src/Core/dafny.swift`](../tools/src/Core/dafny.swift) and `tools/test-*.sh` | Absolute path to `dafny` for `dafny verify` and `dafny audit` (defaults to `dafny` via `/usr/bin/env`). |
| `LEMMASWIFT_JOBS` | [`tools/src/Trust/workspace.swift`](../tools/src/Trust/workspace.swift), [`tools/check.sh`](../tools/check.sh) | Max concurrent module verifications in `lemmaswift check` (defaults to `max(1, min(8, activeProcessorCount / 2))`) and parallel test-suite workers in `tools/check.sh` (defaults to `min(ncpu, 8)`). |
| `LEMMASWIFT_PROFILE` | [`tools/src/Core/ir.swift`](../tools/src/Core/ir.swift) | When `1`, prints per-phase translation and emission timings (`[profile] <module>.<phase> <ms>`) to `stderr`. |
| `LEMMASWIFT` | [`tools/check.sh`](../tools/check.sh) and `tools/test-*.sh` | Path to a prebuilt `lemmaswift` binary for shell test suites (falls back to `swift run --package-path tools --quiet lemmaswift`). |
| `LEMMASWIFT_INNER_JOBS` | [`tools/check.sh`](../tools/check.sh), [`tools/test-verification.sh`](../tools/test-verification.sh) | Parallel fixture worker count inside `test-verification.sh` (defaults to `4`). |
| `LEMMASWIFT_TEST_CACHE` | [`tools/run-swift-test.sh`](../tools/run-swift-test.sh) | Cache directory for content-hashed `libLemmaSwiftCore.dylib` / `LemmaSwiftCore.swiftmodule` test artifacts (defaults to `${TMPDIR:-/tmp}/lemmaswift-core-cache`). |
| `LSC` | [`tools/test-pairs.sh`](../tools/test-pairs.sh) | Optional path to a local `lsc` binary overriding the ephemeral `npm` install of LemmaScript `0.6.1`. |

### Test Suite (`tools/check.sh`)

```sh
./tools/check.sh

# Run an individual suite against an existing debug build
LEMMASWIFT="$(swift build --package-path tools --show-bin-path)/lemmaswift" ./tools/test-verification.sh
```

[`tools/check.sh`](../tools/check.sh) builds `lemmaswift`, precompiles the shared `LemmaSwiftCore` test library once via [`tools/run-swift-test.sh`](../tools/run-swift-test.sh) (`--prebuild-only`), and executes all 23 shell test suites in parallel (scheduled longest-first):

| Suite | Coverage |
| --- | --- |
| [`tools/test-verification.sh`](../tools/test-verification.sh) | End-to-end positive and negative fixture proofs across contracts, integers, bitwise ops, `Data`, `String`, generics, structs, enums, recursion, optionals, closures, `throws`, `extern`, deterministic emission, and `--output` protection. |
| [`tools/test-soundness.sh`](../tools/test-soundness.sh) | Soundness regressions covering fail-closed rejections, SILGen witness-hijack defenses, evaluation order, `ProofAdditions` bypass attempts, `dafny audit` reconciliation, and Dafny proof failures. |
| [`tools/test-conformance.sh`](../tools/test-conformance.sh) | Differential Swift-vs-Dafny oracle running identical Swift inputs through `lemmaswift check` and compiled `swiftc` execution (value agreement, opaque NFC equality, `SIGTRAP` trap rejection, and anti-vacuity mutations). |
| [`tools/test-optionals.sh`](../tools/test-optionals.sh) | `Optional` and `T!` runtime and proof checks (`if let`, `guard let`, `while let`, `??`, chaining, switches, single-operand evaluation, and overload refusals) via `run-swift-test.sh`. |
| [`tools/test-root-proof.sh`](../tools/test-root-proof.sh) | Root workspace verification (`example/Proofs`), freshness checking, and proof-tree drift detection across a multi-file Swift module. |
| [`tools/test-all-satisfy.sh`](../tools/test-all-satisfy.sh) | Pure inline collection closures (`allSatisfy`, `map`, `filter`, `first(where:)`, `firstIndex(where:)`) in executable bodies and specifications via `run-swift-test.sh`. |
| [`tools/test-compiler-context.sh`](../tools/test-compiler-context.sh) | Multi-file `compilationSources`, `sources` selection, `-I` modules, Objective-C bridging headers, `stubModules` isolation, `compilerArguments` validation, and dependency freshness. |
| [`tools/test-enums.sh`](../tools/test-enums.sh) | Associated-value, generic, raw-value, and recursive `indirect` enums, exhaustive `switch` statements/expressions, and unsupported pattern refusals via `run-swift-test.sh`. |
| [`tools/test-contains.sh`](../tools/test-contains.sh) | `Array.contains`, `contains(where:)`, and `String` containment proofs and structural equality gating via `run-swift-test.sh`. |
| [`tools/test-opaque-types.sh`](../tools/test-opaque-types.sh) | Audited `//@ extern opaque`, `opaque(equatable)`, and `opaque(hashable)` types, `swiftc` conformance probes, `Set`/`Dictionary` key gating, and `dafny audit` checks. |
| [`tools/test-structs.sh`](../tools/test-structs.sh) | Stored structs, nested value types, memberwise and reordered initializers, copy-in/copy-out field mutations, cross-file proofs, and refusal boundaries via `run-swift-test.sh`. |
| [`tools/test-untyped-throws.sh`](../tools/test-untyped-throws.sh) | Untyped `throws` (`any Error` / `SwiftAnyError`), typed-to-untyped error widening, mutating throwing methods, `try`, `try?`, `do`/`catch`, `//@ extern` error initializers, and `dafny audit` checks. |
| [`tools/test-annotations.sh`](../tools/test-annotations.sh) | `//@` trivia attachment, orphan/duplicate diagnostics, `__lemma_` helper non-leakage, `//@ opaque` + `//@ pure` rules, and `lemmaswift extract` JSON schema v1 export. |
| [`tools/test-pairs.sh`](../tools/test-pairs.sh) | Paired verification comparison between `lemmaswift` and LemmaScript `0.6.1` (`LSC` or isolated temporary `npm` package) on shared integer and array fixtures. |
| [`tools/test-radix-closures.sh`](../tools/test-radix-closures.sh) | `Int(_:radix:)` and fixed-width radix parsing under `asciiNoCR` and `swiftChecked`, plus fail-closed rejection of non-constant radices in collection closures. |
| [`tools/test-workspace-proof.sh`](../tools/test-workspace-proof.sh) | Workspace lifecycle with real Dafny: nested/quoted paths, `dfyconfig.toml` escaping, `ProofMerge` preservation across `regen` and `check`, relocation freshness, and staged failure diagnostics. |
| [`tools/test-tutorial.sh`](../tools/test-tutorial.sh) | Extracts and verifies code blocks, `lemmaswift.toml` configs, authored proofs, and Swift harnesses directly from `site/src/content/docs/tutorials/`. |
| [`tools/test-text.sh`](../tools/test-text.sh) | `TextProfile` (`asciiNoCR` and `opaque`) unit and Dafny verification/audit checks, confirming NFC literal normalization, capability gating, and zero audit findings. |
| [`tools/test-ls-b18.sh`](../tools/test-ls-b18.sh) | Constrained extensions with concrete same-type `where` clauses, tuple switches, fixed-width ASCII parsing bounds, and `opaque` rejection of `asciiNoCR`-only operations. |
| [`tools/test-naming.sh`](../tools/test-naming.sh) | Isolated `DafnyNameAllocator` tests covering reserved Dafny words (including `array2`..`arrayN` and `bv0`..`bvN`), shadowed locals, Unicode fallbacks, and companion collision avoidance. |
| [`tools/test-nominals.sh`](../tools/test-nominals.sh) | Isolated `NominalCatalog` + SourceKit tests checking compiler USRs, nested types, extensions, `Equatable`/`Hashable` witness detection, and unsupported-nominal refusals. |
| [`tools/test-fixtures.sh`](../tools/test-fixtures.sh) | `lemmaswift bindings` JSON determinism, UTF-8 byte-offset accuracy on non-ASCII sources, overload USR disambiguation, and CLI argument error handling. |
| [`tools/test-workspace.sh`](../tools/test-workspace.sh) | Isolated `config.swift`, `ProofAdditions`, `ProofMerge`, and workspace write/manifest contract tests (`workspace-contract-tests.swift`) independent of Swift translation. |
