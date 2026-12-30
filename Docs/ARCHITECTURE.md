# Architecture

LemmaSwift (`lemmaswift`) is a flat, single-target Swift 6 verifier ([`tools/Package.swift`](../tools/Package.swift)) that translates annotated Swift value-semantics code into Dafny 4.11 proof obligations. Production code lives in 23 Swift files across five dependency layers under [`tools/src/`](../tools/src), delegating Swift parsing and static semantics to the official Apple Swift toolchain and deductive verification and axiom auditing to Dafny and Z3.

For the formal proof claim and trust boundaries, see [SEMANTICS.md](SEMANTICS.md). For subsystem modeling rationales, see [DESIGN.md](DESIGN.md). For supported Swift constructs and specification syntax, see [SUBSET.md](SUBSET.md) and [ANNOTATIONS.md](ANNOTATIONS.md).

---

## System Boundaries

LemmaSwift splits authority across three strict layers so it never re-implements Swift typechecking or hides unverified axioms:

| Layer | Components | Owned Responsibilities |
| --- | --- | --- |
| **1. Official Swift Toolchain** | `SwiftParser`, `SwiftSyntax`, `SwiftOperators` (`603.0.2`), `swiftc`, and in-process `sourcekitdInProc` paired via `dladdr` | Tokenization, grammar, operator folding, name lookup, overload selection, generic specialization, `typealias` expansion, `swiftc -typecheck` validation (on original sources, conformance probes, and shadow specification helpers), `swiftc -emit-silgen -whole-module-optimization` witness-table extraction, and UTF-8 offset-keyed declaration USRs and canonical expression/variable types. |
| **2. LemmaSwift Translator** | Five layered directories in [`tools/src/`](../tools/src) (`Core/` -> `Trust/` -> `Compiler/` -> `Frontend/` -> `CLI/`) plus [`tools/sourcekit/`](../tools/sourcekit) | `lemmaswift.toml` workspace configuration and `stubModules` isolation, `//@` directive attachment and proof-dialect rewriting (`SpecificationSource`), fail-closed subset admission, structural `Equatable`/`Hashable`/`Comparable` witness checks, typed Verification IR (`VerificationFunction` and 121 `BuiltinOp` opcodes), pre-emission IR validation, ANF executable lowering (`DafnyLowering`), deterministic USR-to-Dafny naming (`DafnyNameAllocator`), on-demand axiom-free `__LemmaSwiftSupport.dfy` emission, additions-only `ProofMerge` and `ProofAdditions` token validation, and atomic `proof-manifest.json` freshness tracking. |
| **3. Dafny & Z3 Verifier** | `dafny verify` and `dafny audit` (Dafny 4.11 + Z3) | Discharging preconditions, postconditions, loop invariants, termination metrics (`decreases`), inductive datatype inhabitation, `function ... by method` logical/executable equivalence, and arithmetic/index/slice safety assertions (`allow-warnings = false`), followed by `dafny audit` enumeration of every `{:axiom}` and `assume {:axiom}` construct. |

Three invariants enforce these boundaries across every translation run:

- **Runtime toolchain pairing (`dladdr`):** `SwiftCompiler.executable()` resolves the loaded `sourcekitd_initialize` symbol via `dladdr` and invokes `bin/swiftc` from that exact toolchain installation, preventing ABI, SDK, or standard-library drift between `swiftc` on `PATH` and `sourcekitdInProc`. `SwiftCompiler.validateIntegerTarget` also queries `swiftc -print-target-info` to ensure a 64-bit `Int` target.
- **Immutable UTF-8 source snapshots:** SourceKit queries bind expressions and symbols by UTF-8 byte offset. `CompilerSession` snapshots every source file's raw bytes before opening SourceKit and re-verifies `validateSnapshot()` across compiler queries so concurrent edits on disk fail closed rather than misaligning offsets.
- **Fail-closed semantic authority:** Missing SourceKit types or USRs immediately raise a located `TranslationError` rather than falling back to identifier-spelling heuristics. Conversely, Swift compiler acceptance never implies verification support: every resolved declaration, operator, initializer, conformance witness, and standard-library call must match an explicit modeled rule.

---

## Pipeline

```text
Swift sources + lemmaswift.toml (+ compilationSources + stubModules)
  │
  ├── Stage 1: CompilerSession & SpecificationSource
  │     SwiftSyntax //@ attachment, stubModules compilation, swiftc -typecheck,
  │     shadow __lemma_* specification helpers, SourceKit USR/type indexing,
  │     and on-demand SILGen protocol witness extraction
  │
  ├── Stage 2: Nominal Modeling & Verification IR
  │     NominalCatalog/NominalModels, stubModules symbol/type isolation,
  │     ProofContext binding remap, and Swift-to-IR translation
  │     (VerificationFunction, VerificationDatatype, 121 typed BuiltinOps)
  │
  ├── Stage 3: Pre-Emission IR Gate & DafnyLowering
  │     validateVerificationFunctions (arity, textProfile, String.Index & throw scopes)
  │     and statement-ordered executable lowering (checks, closures, SwiftTextOrigin)
  │
  ├── Stage 4: Logical Emission & On-Demand Support
  │     USR-keyed DafnyNameAllocator, logical contract/function rendering,
  │     and zero-axiom __LemmaSwiftSupport.dfy tailored via DafnySupportNeeds
  │
  └── Stage 5: ProofMerge, ProofAdditions Gate, Staged Verify + Audit, & Commit
        Three-way .dfy.gen -> .dfy merge, static Dafny lexer gate, parallel staged
        dafny verify + 1-to-1 dafny audit reconciliation, and proof-manifest.json commit
```

### Stage 1: `CompilerSession` and `SpecificationSource`

1. **Workspace and stub setup:** For configured workspaces, `WorkspaceConfiguration` parses `lemmaswift.toml`, resolves `sources` and `compilationSources` under `sourceRoot`, validates compiler context flags against an explicit allowlist, and compiles any `stubModules` (`ModuleName:relative/path/Stub.swift`) into isolated temporary `.swiftmodule` artifacts after checking syntactically and semantically that no stub extends modeled `Swift` or `Foundation` types.
2. **Syntax and directive attachment:** `extractModule` parses Swift files with `SwiftParser` and folds operators with `SwiftOperators`. `SourceAnnotations` attaches `//@` directives from token trivia to declarations, loops, statements, and block closing braces by UTF-8 offset, rejecting trailing same-line comments, duplicate markers, invalid combinations, and unconsumed orphan directives.
3. **Original typecheck and conformance probes:** `SwiftCompiler.typecheck` runs `swiftc -typecheck` on the unmodified module sources, then re-checks temporary conformance probes for any `//@ extern opaque(...)` declarations (`Equatable` / `Hashable` checks) and `//@ extern` error initializers (`Swift.Error` checks).
4. **Shadow specification helpers (`SpecificationSource`):** `spec.swift` parses `//@` expressions under an extended precedence table (`==>` above `<==>`, both below ternary) and rewrites proof-dialect escapes (`\result`, `\old(...)`, `\index`, `forall`, `exists`, `perm`) into valid Swift calls against typed prelude stubs. `SpecificationSource` appends cloned declaration headers (`__lemma_<UUID>_check_<N>`) and combined body clones (`__lemma_<UUID>_body_<owner>`) inside matching `extension` scopes (using `NestedTypeScopeTable` to qualify ancestor-sibling nested types and blanking `private` on enclosing nested nominals in place with 7 spaces so byte offsets never shift).
5. **SourceKit indexing and SILGen witness oracle:** `CompilerSession` opens `sourcekitdInProc` on each shadow source buffer, pre-indexing `indexsource` declarations/references and fully qualified `expression.type` and `variable.type` spans alongside on-demand `cursorinfo` symbol lookups. When nominal equality, hashing, `RawRepresentable`, or `Comparable` conformance is queried, `SwiftCompiler.emitWitnessTableEvidence` lazily runs `swiftc -emit-silgen -whole-module-optimization` to inspect compiled protocol witness tables and callee `function_ref` graphs.

### Stage 2: Nominal Modeling and `VerificationFunction` / `BuiltinOp` IR

1. **Nominal catalog and structural witness verification:** `NominalCatalog` indexes structs, enums, members, extensions (including extensions through `typealias`), and explicit witness declarations by compiler USR. `NominalModels` builds reachable `VerificationDatatype` and `VerificationOpaqueType` values on demand, verifying via SILGen witness tables that `Equatable`, `Hashable`, `RawRepresentable`, and derived `Comparable` witnesses are genuinely compiler-synthesized or exact vetted standard-library thunks.
2. **Stub-module isolation:** When `stubModules` are configured, `enforceStubModuleIsolation` and `validateStubIsolationOnDatatypes` verify that no selected callable signature, body, specification helper, or modeled datatype field references any symbol or type from a stub module (unless explicitly declared `//@ extern opaque(...)`).
3. **Signature and body translation:** `signature`, `propertySignature`, and `initializerSignature` resolve callable USRs, generic `Equatable`/`Hashable` bounds, extension same-type substitutions, default arguments, result-type probes, and `//@ extern` parameter classifications (enforcing a strict compiler-typed allowlist on ignored diagnostic arguments and omitted defaults). `ProofContext` maps cloned helper parameters, locals, `\result`, and offset-keyed `//@ ghost` bindings back to source USRs. `ExpressionTranslator` lowers contracts and bodies into `VerificationFunction`, `VerificationStatement`, and `VerificationExpression` nodes using a closed `BuiltinOp` enum of 121 operations, single-evaluation `.optionalMatch` and `.matched` nodes, left-to-right `evalInOrder` stdlib combinators, and unified per-field initializer lowering (`lowerInitializerBody`).

### Stage 3: Pre-Emission Validation and `DafnyLowering`

1. **Core IR invariant gate:** `validateVerificationFunctions` audits every lowered `VerificationFunction` and `VerificationDatatype` before emission, checking `BuiltinDescriptor` arities, `TextProfile` (`asciiNoCR` vs. `opaque`) capability requirements, specification-only (`spec.old`, `seq.perm`) and nondeterministic (`int.randomInRange`, `int.randomInClosedRange`, `data.unknownStartIndex`) placement rules, constructor `fieldOrder` permutations, strict function-local `String.Index` isolation, `throw`/`try` scope containment, and lexical closure of synthetic `#...` binders.
2. **Executable statement lowering (`DafnyLowering`):** `transform.swift` lowers imperative IR into sequential Dafny statements for `method` and `by method` bodies:
   - Evaluates non-atomic subexpressions left-to-right into typed temporaries and lowers `&&`/`||` via short-circuit branches.
   - Emits 64-bit `SwiftInt` (in `swiftChecked` mode) and fixed-width integer overflow assertions, division/remainder zero and `MIN / -1` checks, bitwise shift-width assertions, array/slice/`Data` bounds checks, and all `BuiltinOp.executablePreconditions`.
   - Emits `forall ... ensures true { ... }` runtime-safety blocks for pure inline collection closures (`map`, `compactMap`, `filter`, `allSatisfy`, `contains(where:)`, `first(where:)`, `firstIndex(where:)`, `lastIndex(where:)`, `zip(...).map`, and `Dictionary.merging`).
   - Lowers mutating value-type calls and nested `struct`/array path updates into immutable copy-in/copy-out assignments, `throws` / `do`/`catch` into `SwiftResult<T, E>` returns and labeled blocks, and `String.Index` provenance into per-function monotonic `SwiftTextOrigin` counters.

### Stage 4: Dafny Emission and On-Demand `__LemmaSwiftSupport.dfy`

1. **Deterministic naming (`DafnyNameAllocator`):** Compiler USRs, generic parameters, datatype destructors, and companion declarations (`_pure`, `_ensures`, `_assume_final`) are mapped to collision-free Dafny identifiers escaping all Dafny keywords (including `array2`..`arrayN` and `bv0`..`bvN`) with independent per-prefix counters (`res0`, `tmp1`, `q0`) so unrelated edits do not renumber existing proof anchors.
2. **Logical expressions and pure functions:** Contracts render in mathematical integer arithmetic via `DafnyContext.expression`. Transparent `//@ pure` callables emit `function <name>(...) { <logical> } by method { <lowered> }` plus a companion `lemma <name>_ensures` when postconditions exist; if `derivedLogicalBody` cannot fold imperative control flow (such as loops, `mutating` calls, or `do`/`catch`), LemmaSwift emits a bodyless `function <name>_pure(...)` slot for the user to define in `.dfy`. Adding `//@ opaque` emits `function {:opaque} <name>(...)` with `ensures` directly on the function header and `reveal <name>();` inside `by method`.
3. **On-demand `__LemmaSwiftSupport.dfy`:** `DafnySupportNeeds` traverses all module datatypes and functions to emit only the support definitions required by the module (core sequence/division helpers, `Option`, `SwiftResult`, `SwiftAnyError`, `SwiftRange`/`SwiftClosedRange`, `SeqCompact`, `MapFromSeq`, ASCII integer/radix parsers, `asciiNoCR` or `opaque` `SwiftText` models, `SwiftTextIndex`, `SwiftData`, `SwiftUUID`, fixed-width integers, byte-swap helpers, pure-arithmetic bitwise operators, nominal `datatype` and audited `type {:axiom}` declarations, and `swiftChecked` subset types). Support definitions introduce zero hidden axioms.

### Stage 5: Staged `ProofMerge`, `ProofAdditions` Gate, `dafny verify` + `dafny audit`, and Commit

1. **Additions-only `ProofMerge`:** In configured workspaces, each selected Swift file produces a `.dfy.gen` baseline alongside an editable `.dfy` proof file (plus module-wide `__LemmaSwiftSupport.dfy` and `dfyconfig.toml`). When `.dfy.gen` changes, `ProofMerge.merge` extracts authored lines added to the previous baseline and re-anchors them into the new baseline using `CollectionDifference` line matches, unique surrounding baseline lines, empty-body anchors (`_ensures` lemmas), and bodyless-slot anchors (`_pure` functions). Modifying, deleting, or reordering any generated baseline line, hand-editing `__LemmaSwiftSupport.dfy`, or hitting an ambiguous anchor fails closed with a merge diagnostic.
2. **Static `ProofAdditions` gate:** `ProofAdditions.validate` runs a full Dafny lexer over every merged `.dfy` file and standalone `proofFiles` entry. It verifies that baseline lines keep their exact token stream (preventing comment/string wrapping or `\r` comment-termination tricks) and rejects `assume`, `expect`, `decreases *`, `{:axiom}`, `@Axiom`, `{:only}`, `@VerifyOnly`, `{:extern}`, `{:verify false}`, `{:termination false}`, `include`, bodyless authored declarations, added `requires` on generated headers, and control-flow wrapping, `return`/`break`/`continue`, bare `:=`/`:|` assignments, or identifier shadowing inside generated bodies.
3. **Parallel staged `dafny verify` and `dafny audit`:** `verifyWorkspaceModules` writes each module's merged `.dfy` files and `dfyconfig.toml` (`allow-warnings = false`, `unicode-char = true`) into an isolated temporary directory (`LemmaSwift-proof-<UUID>`) in parallel:
   - Runs `dafny verify --verification-time-limit <timeout>` (default `120` seconds for workspaces; `30` seconds for direct single-file `check`).
   - Runs `dafny audit` (`auditStagedModule`) and parses every auditor warning, requiring a 1-to-1 line-level match against generated `{:axiom}` declarations (`//@ extern` callables, `//@ extern opaque(...)` types, `//@ assume_final` lemmas) or `assume {:axiom}` statements (`//@ assume`) in `.dfy.gen`.
4. **Atomic commit and `proof-manifest.json`:** Only after all selected modules pass verification and audit does `commitWorkspace` re-check source, configuration, dependency, and `.dfy` snapshots against concurrent modification, atomically write changed `.dfy.gen`, `.dfy`, and `dfyconfig.toml` files, and write `proof-manifest.json` last with SHA-256 hashes of configuration, sources, compilation arguments, toolchain version, dependencies, generated baselines, and merged proofs.

---

## Codebase Map

All 23 production Swift files compile into the single `LemmaSwiftTools` executable target defined in [`tools/Package.swift`](../tools/Package.swift), bridged to SourceKit via [`tools/sourcekit/sourcekit.h`](../tools/sourcekit/sourcekit.h) and [`tools/sourcekit/module.modulemap`](../tools/sourcekit/module.modulemap). Dependencies flow strictly upward from `Core/` -> `Trust/` -> `Compiler/` -> `Frontend/` -> `CLI/`.

### `Core/` — Verification IR, Builtin Contracts, Lowering, and Dafny Backend (6 files)

| File | Responsibility |
| --- | --- |
| [`tools/src/Core/ir.swift`](../tools/src/Core/ir.swift) | Defines `VerificationType`, `FixedIntKind`, `OpaqueCapability`, the 121-case `BuiltinOp` enum, `CollectionClosureOp`, `RawModule` syntax records, `VerificationFunction` / `VerificationExpression` / `VerificationStatement` IR nodes and tree walkers, `ProfileTimer`, and `SourceSpan` / `TranslationError` location helpers. |
| [`tools/src/Core/builtins.swift`](../tools/src/Core/builtins.swift) | Exhaustive `BuiltinDescriptor` contract table (arity, evaluation policy, `Data` `startIndex` contract, closure totality, text-profile requirement, and support flags) and `executablePreconditions` for all 121 `BuiltinOp` cases, plus pre-emission `validateVerificationFunctions` IR invariant validation. |
| [`tools/src/Core/text.swift`](../tools/src/Core/text.swift) | Implements `TextProfile` (`asciiNoCR` and `opaque`), string-literal validation and NFC canonical normalization, profile capability gating, Dafny string literal chunking/escaping, text `BuiltinOp` rendering, and `SwiftText` / `SwiftCharacter` support declarations. |
| [`tools/src/Core/transform.swift`](../tools/src/Core/transform.swift) | Implements `DafnyLowering`: statement-ordered ANF lowering of executable bodies, short-circuit Boolean logic, checked arithmetic and builtin safety assertions, quantified collection-closure safety blocks, `do`/`catch` and `try` propagation, copy-in/copy-out path updates, and `SwiftTextOrigin` provenance tracking. |
| [`tools/src/Core/dafny.swift`](../tools/src/Core/dafny.swift) | Implements `DafnyContext`, `DafnyNameAllocator` deterministic USR-to-Dafny identifier allocation, recursive structural `validity` predicates, logical expression and `BuiltinOp` rendering, CPS `lowerPureExpression` and `derivedLogicalBody` symbolic derivation, verified/extern/`_pure`/`_ensures`/`_assume_final` declaration emission, and `runDafnyProcess` / `verifyDafny`. |
| [`tools/src/Core/dafny-support.swift`](../tools/src/Core/dafny-support.swift) | Collects module-wide `DafnySupportNeeds` and emits axiom-free `__LemmaSwiftSupport.dfy` definitions on demand (sequences, `Option`, `SwiftResult`, `MapFromSeq`, ASCII decimal/radix parsers, `SwiftTextIndex`, `SwiftData`, `SwiftUUID`, fixed-width integers, byte swapping, pure-arithmetic bitwise helpers, nominal datatypes, audited opaque types, and `swiftChecked` subset types). |

### `Trust/` — Proof-Additions Gate and Workspace Governance (2 files)

| File | Responsibility |
| --- | --- |
| [`tools/src/Trust/proof_additions.swift`](../tools/src/Trust/proof_additions.swift) | Full Dafny lexer (`ProofAdditions.lex`) and additions-only proof validator: enforces token-for-token preservation of `.dfy.gen` baseline lines, rejects verification-bypass attributes, keywords, `include` directives, and `\r` line breaks, and guards generated headers and bodies against contract weakening, early exits, variable shadowing, or bare assignments. |
| [`tools/src/Trust/workspace.swift`](../tools/src/Trust/workspace.swift) | Workspace source/dependency discovery, SHA-256 content and directory symlink hashing, three-way `ProofMerge` regeneration, `dfyconfig.toml` and `WorkspaceManifest` (`proof-manifest.json`) planning, parallel staged `dafny verify` and 1-to-1 `dafny audit` reconciliation, failure path/owner annotation, and atomic preflight-checked commits (`check`, `gen`, `regen`, `freshness`, `proof-paths`). |

### `Compiler/` — Toolchain Pairing, SourceKit Sessions, and Specification Synthesis (4 files)

| File | Responsibility |
| --- | --- |
| [`tools/src/Compiler/sourcekit.swift`](../tools/src/Compiler/sourcekit.swift) | `dladdr`-paired `SwiftCompiler` driver (`-typecheck`, `-print-target-info` 64-bit target check, `-emit-silgen` `WitnessTableEvidence` parser, `-emit-module` stub builder, allowlisted `compilerArguments`), immutable snapshot-checked `CompilerSession`, in-process `SourceKitRequest` / `SourceKitBridge`, and deterministic `CompilerBindings` reports. |
| [`tools/src/Compiler/annotations.swift`](../tools/src/Compiler/annotations.swift) | Reads `//@` directives from `SwiftSyntax` token trivia (`SourceAnnotations` and `AnnotationScanner`), enforces standalone-line and attachment rules across declarations, properties, initializers, loops, statements, and block braces, validates directive combinations, and rejects orphan annotations. |
| [`tools/src/Compiler/spec.swift`](../tools/src/Compiler/spec.swift) | Parses Swift files with `SwiftOperators` (`parseSwiftSyntax`) and rewrites the specification dialect (`==>`, `<==>`, `\result`, `\old`, `\index`, `forall`, `exists`, `perm`) into compiler-checkable Swift `ExprSyntax` (`parseSpecification`), validating string escapes and disallowed specification constructs. |
| [`tools/src/Compiler/resolve-specs.swift`](../tools/src/Compiler/resolve-specs.swift) | Builds `NestedTypeScopeTable`, synthesizes shadow Swift specification helpers and combined body clones (`SpecificationSource`, `ProofSites`, `EditedSource`), remaps helper USRs, `\result`, and offset-keyed `//@ ghost` variables back to source declarations (`ProofContext`), and resolves `//@ type` `int`/`nat` refinements. |

### `Frontend/` — Declaration Selection, Nominal Catalog, and Swift-to-IR Translation (8 files)

| File | Responsibility |
| --- | --- |
| [`tools/src/Frontend/extract.swift`](../tools/src/Frontend/extract.swift) | Selects `//@ verify` and `//@ extern` functions, computed properties, initializers, `//@ extern opaque(...)` types, and unselected `//@ contract` items into `RawModule`, enforcing declaration-level modifiers, owner rules (including stateless classes and `//@ assume_final`), and unsupported-syntax checks. |
| [`tools/src/Frontend/nominals.swift`](../tools/src/Frontend/nominals.swift) | Builds `NominalCatalog` and `NominalShape`: indexes compiler-bound structs, enums, extensions, `typealias`es, and explicit protocol witnesses; validates stored properties, enum cases, raw types, benign attributes, and synthesized/authored memberwise struct construction (`NominalConstruction`). |
| [`tools/src/Frontend/types.swift`](../tools/src/Frontend/types.swift) | Maps compiler type spellings and associated member types (`Element`, `Index`, `Bound`, `SubSequence`) into `VerificationType`, constructs on-demand `VerificationDatatype` and `VerificationOpaqueType` models (`NominalModels`), and verifies structural `Equatable`, `Hashable`, `RawRepresentable`, and `Comparable` witnesses against SILGen evidence. |
| [`tools/src/Frontend/resolve.swift`](../tools/src/Frontend/resolve.swift) | Orchestrates single-file (`translateSource`) and multi-file (`translateModule`) translation: compiles and isolates `stubModules`, runs conformance probes, resolves `FunctionSignature`s and constrained extensions, classifies `//@ extern` parameters and safe omitted defaults, and lowers struct, enum, and `Foundation.Data` initializers (`lowerInitializerBody`). |
| [`tools/src/Frontend/expressions.swift`](../tools/src/Frontend/expressions.swift) | Implements core `ExpressionTranslator`: variable/field/tuple/constant references, verified function/method/operator calls, default argument expansion, memberwise and raw-value construction, `Optional` wrapping/chaining/coalescing, subscripts and range slices, literals, quantifiers, `\old(...)`, `if` expressions, and `Equatable`/`Comparable` operators. |
| [`tools/src/Frontend/expressions-stdlib.swift`](../tools/src/Frontend/expressions-stdlib.swift) | Provides evaluation-order-preserving combinators (`MatchedMemberCall`, `evalInOrder`, `emitBuiltin`, `withOrderedClosedRange`), translates `Int`/fixed-width conversions, `Range`, `Foundation.Data`, `String`, `Array`/`ArraySlice`, `Set`, `Dictionary`, `try`/`try?`/`Result.get()`, and total inline collection closures (`map`, `compactMap`, `filter`, `allSatisfy`, `contains`, `first`, `firstIndex`, `lastIndex`, `zip.map`, `merging`), and enforces the ignored `//@ extern` argument allowlist. |
| [`tools/src/Frontend/statements.swift`](../tools/src/Frontend/statements.swift) | Translates local bindings, tuple destructuring, IIFEs, non-capturing local functions, `guard`/`if` statements and pattern conditions, `while` and `for ... in` loops (ranges, sequences, `reversed()`, `zip`, `\index`), `do`/`catch` and `throw`, path/collection mutations, compound assignments, delegating `self.init`, `Swift.assert`/`precondition`/`fatalError`, and loop-desugared `reduce`/`forEach`. |
| [`tools/src/Frontend/statements-switch.swift`](../tools/src/Frontend/statements-switch.swift) | Translates exhaustive `switch` statements and specification/closure `switch` expressions across modeled enums, `Optional`, `Result`, 2-to-4 element tuples, and scalar/struct/opaque constants and integer ranges, including multi-case arms, single-layer nested enum patterns, unconditional `fallthrough`, and tail `break`. |

### `CLI/` — Command Dispatch, Configuration, and Extract Export (3 files)

| File | Responsibility |
| --- | --- |
| [`tools/src/CLI/cli.swift`](../tools/src/CLI/cli.swift) | `@main` entry point (`LemmaSwiftCLI`): parses CLI commands (`bindings`, `extract`, `gen`, `check`, `regen`, `freshness`, `proof-paths`, `version`, `help`), dispatches between direct-file translation (with exclusive `--output` overwrite protection) and workspace commands, and formats top-level `lemmaswift:` stderr diagnostics. |
| [`tools/src/CLI/config.swift`](../tools/src/CLI/config.swift) | Parses and validates `lemmaswift.toml` (`version = 1` and `[[modules]]`), enforces disjoint proof roots, non-overlapping module sources, safe relative paths, and `stubModules` specifications, discovers ancestor configurations, and computes `proof-manifest.json` placement. |
| [`tools/src/CLI/extract-export.swift`](../tools/src/CLI/extract-export.swift) | Implements `lemmaswift extract <source.swift>` JSON schema v1 export, serializing verified/extern functions, initializers, computed properties, disambiguated declaration IDs, body-free signatures, contract clauses, type refinements, and unselected `//@ contract` declarations. |

---

## Diagnostics

Every failed CLI invocation exits with a nonzero status, leaves target output and workspace proof files unmodified, and prints an error to `stderr` identifying the pipeline stage that rejected the input:

| Pipeline Stage | Prefix / Format | What Stopped and How to Inspect |
| --- | --- | --- |
| **1. Swift Compiler (`swiftc`)** | `<path>:<line>:<col>: error: <message>` (with source line and `^` caret) | Original Swift sources, `stubModules`, or `//@ extern` conformance probes failed `swiftc -typecheck`, or `compilerArguments` / target architecture validation failed. Check imports, SDK/target flags in `lemmaswift.toml`, and Swift type errors. |
| **2. LemmaSwift Frontend & IR** | `lemmaswift: <file>:<line>:<column>: <message>` (or `lemmaswift: <message>`) | Directive placement, subset admission, missing SourceKit bindings, witness verification, or Core IR validation failed. Check [SUBSET.md](SUBSET.md) and [ANNOTATIONS.md](ANNOTATIONS.md), or inspect raw facts with `lemmaswift extract` and `lemmaswift bindings`. |
| **3. Proof Workspace & Gate** | `lemmaswift: Disallowed proof additions in <file>:` or `Proof merge conflict in '<file>'` | Authored `.dfy` edits modified/deleted a `.dfy.gen` baseline line, hit an ambiguous regeneration anchor, violated `ProofAdditions` token rules, or left the workspace stale under `freshness`. |
| **4. Dafny Verify & Audit** | `lemmaswift: Dafny rejected module '<M>':` or `Dafny audit rejected module '<M>'` | A contract, overflow/bounds check, termination metric, or `dafny audit` axiom check failed in staged verification. Inspect the attributed `[Swift: <owner>]` declaration and inlined staged Dafny snippet. |

### LemmaSwift Located Diagnostics and Specification Re-Anchoring

Frontend and IR errors use `TranslationError` ([`tools/src/Core/ir.swift`](../tools/src/Core/ir.swift)). When an error occurs while visiting a `SwiftSyntax` node or `SourceAnnotation`, `locating(_:file:_:)` attaches a 1-based `SourceSpan` (`file:line:column`):

```text
lemmaswift: Sources/Core/Item.swift:12:14: Record access requires a compiler-bound stored field; computed properties must be annotated //@ verify
```

LemmaSwift emits descriptive text messages and does not assign numeric diagnostic codes. File-, CLI-, and workspace-level errors omit the `file:line:column:` prefix (for example, `lemmaswift: Proof workspace is stale:`).

Because `//@` specifications are typechecked inside synthesized `__lemma_<UUID>_*` Swift helper functions in `SpecificationSource`, `ExpressionTranslator` suppresses shadow-file spans while `inSpecification` is active, and `ProofContext` ([`tools/src/Compiler/resolve-specs.swift`](../tools/src/Compiler/resolve-specs.swift)) re-anchors any `TranslationError` or `SwiftCompilerError` back onto the originating `//@` directive's line and start column in the real Swift source file. If a specification expression itself contains a Swift type error (such as an out-of-scope identifier or a non-`Bool` expression in `//@ ensures`), SourceKit prints the underlying Swift compiler diagnostic on the temporary `__lemma_<UUID>_*` helper followed by LemmaSwift's re-anchored diagnostic on your `//@` line:

```text
lemmaswift: Sources/Core/Item.swift:8:3: Missing compiler type at byte 1473: missingName
```

### Imperative `//@ pure` Functions and Unfilled `<name>_pure` Slots

When a `//@ pure` function has an expression-derivable body (assignments, branches, exhaustive switches, `Optional` matches, pure local value updates, or `try` propagation), `derivedLogicalBody` ([`tools/src/Core/dafny.swift`](../tools/src/Core/dafny.swift)) automatically synthesizes its logical Dafny expression.

When a `//@ pure` function contains imperative constructs without a closed-form logical derivation (`while` or `for` loops, `reduce`, `forEach`, `mutating` method calls, `do`/`catch`, or reachable `fatalError`), LemmaSwift emits a delegation to a bodyless companion `<name>_pure` slot:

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

Until `<name>_pure` is given a `{ ... }` body in the module's `.dfy` file, `<name>_pure` is uninterpreted, so `lemmaswift check` fails in Dafny with `Error: a postcondition could not be proved on this return path` pointing to `by method {` (and `ProofAdditions` / `dafny audit` reject unproved bodyless additions). To complete the proof:

1. Run `lemmaswift check --emit-only` (or `lemmaswift regen`) to write the `.dfy.gen` baseline and `.dfy` file under `proofRoot`.
2. Add the `{ <logical-expression> }` body immediately below `function <name>_pure(...)` in the `.dfy` file (`ProofMerge.bodylessSlotAnchor` preserves this body across future regenerations) and prove any needed loop invariants inside the `by method` block.
3. Re-run `lemmaswift check` to verify equivalence and audit cleanliness.

### Staged Dafny Verification and Audit Failure Mapping

For direct single-file runs (`lemmaswift check Foo.swift`), Dafny diagnostics reference the temporary file (`verification.dfy`); run `lemmaswift gen Foo.swift` to inspect the emitted Dafny directly.

For configured workspace runs (`lemmaswift check --config lemmaswift.toml`), verification and auditing run in a temporary staging directory before any disk writes occur. When `dafny verify` or `dafny audit` fails, `annotateDafnyFailure` ([`tools/src/Trust/workspace.swift`](../tools/src/Trust/workspace.swift)):

1. Rewrites temporary staging directory paths back to `<proofRoot>/<relative>.dfy(line,col)`.
2. Scans upward in the staged Dafny file for the nearest `// Swift: <declaration>` header (`enclosingSwiftFunction`) and appends `[Swift: <owner>]`.
3. Tags any proof file whose staged contents differ from disk with `staged, not written to disk`, inlines the exact failing staged Dafny line (`    > <line> | <snippet>`), leaves on-disk `.dfy` files untouched, and appends a recovery note:

```text
lemmaswift: Dafny rejected module 'SearchCore':
Proofs/SearchCore/BinarySearch.dfy(30,40): Error: assertion might not hold [staged, not written to disk; Swift: binarySearch]
    > 30 | assert -9223372036854775808 <= tmp3 <= 9223372036854775807;

Dafny program verifier finished with 3 verified, 1 error
Note: on-disk proof files under 'Proofs/SearchCore' were not updated because verification failed; run 'lemmaswift check --emit-only' (or 'lemmaswift regen') to write the updated .dfy files before inspecting or editing proof hints.
```

If `dafny verify` succeeds but `dafny audit` finds an `{:axiom}` or `assume {:axiom}` that does not match a generated trust line in `.dfy.gen`, `auditStagedModule` aborts before commit with `lemmaswift: Dafny audit rejected module '<name>' with unauthorized trust assumption(s):` and lists each offending `<proofRoot>/<file>.dfy(line,col)` location.

---

## Building and Testing

### Prerequisites

- **Platform & Swift toolchain:** macOS 14 or later with a Swift 6 toolchain that includes `sourcekitdInProc.framework` (selected via `xcode-select` or `SWIFT_EXEC`). `SwiftSyntax` is pinned to exact version `603.0.2` in [`tools/Package.swift`](../tools/Package.swift).
- **Verifier & test tools:** Dafny `4.11` (with bundled Z3) on `PATH` or via `LEMMASWIFT_DAFNY`, plus `bash` and `jq` for shell test suites (`node`/`npm` or `LSC` is additionally used by `test-pairs.sh`).

### Build Commands

Build the `lemmaswift` executable in debug or release configuration with Swift Package Manager:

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
| `SWIFT_EXEC` | [`tools/Package.swift`](../tools/Package.swift), [`tools/run-swift-test.sh`](../tools/run-swift-test.sh), [`tools/test-conformance.sh`](../tools/test-conformance.sh), [`tools/test-tutorial.sh`](../tools/test-tutorial.sh) | Selects the `swiftc` binary used during package build and test-harness compilation so `sourcekitdInProc` links against `<toolchain>/lib` (defaults to `xcrun --find swiftc` on macOS or `which swiftc` elsewhere). At runtime, `lemmaswift` pairs `swiftc` directly from the loaded `sourcekitdInProc` path via `dladdr`. |
| `LEMMASWIFT_DAFNY` | [`tools/src/Core/dafny.swift`](../tools/src/Core/dafny.swift) and `tools/test-*.sh` | Absolute path to the `dafny` executable used for `dafny verify` and `dafny audit` (defaults to `dafny` via `/usr/bin/env`). |
| `LEMMASWIFT_JOBS` | [`tools/src/Trust/workspace.swift`](../tools/src/Trust/workspace.swift), [`tools/check.sh`](../tools/check.sh) | Maximum concurrent module verifications inside `lemmaswift check` (defaults to `max(1, min(8, activeProcessorCount / 2))`) and parallel test-suite workers in `tools/check.sh` (defaults to `min(ncpu, 8)`). |
| `LEMMASWIFT_PROFILE` | [`tools/src/Core/ir.swift`](../tools/src/Core/ir.swift) | When set to `1`, prints per-phase translation and emission timings (`[profile] <module>.<phase> <ms>`) to `stderr`. |
| `LEMMASWIFT` | [`tools/check.sh`](../tools/check.sh) and `tools/test-*.sh` | Path to a prebuilt `lemmaswift` executable used by shell test suites (falls back to `swift run --package-path tools --quiet lemmaswift` when unset). |
| `LEMMASWIFT_INNER_JOBS` | [`tools/check.sh`](../tools/check.sh), [`tools/test-verification.sh`](../tools/test-verification.sh) | Parallel fixture-verification worker count inside `test-verification.sh` (defaults to `4`). |
| `LEMMASWIFT_TEST_CACHE` | [`tools/run-swift-test.sh`](../tools/run-swift-test.sh) | Directory caching the content-hashed `libLemmaSwiftCore.dylib` / `LemmaSwiftCore.swiftmodule` test library (defaults to `${TMPDIR:-/tmp}/lemmaswift-core-cache`). |
| `LSC` | [`tools/test-pairs.sh`](../tools/test-pairs.sh) | Optional path to a local `lsc` binary overriding the isolated temporary `npm` install of LemmaScript `0.6.1`. |

### Test Suite (`tools/check.sh`)

Run the full verification and unit test gate from the repository root:

```sh
./tools/check.sh

# Run a single suite against an existing debug build
LEMMASWIFT="$(swift build --package-path tools --show-bin-path)/lemmaswift" ./tools/test-verification.sh
```

[`tools/check.sh`](../tools/check.sh) builds `lemmaswift`, precompiles the shared `LemmaSwiftCore` dynamic test module once via [`tools/run-swift-test.sh`](../tools/run-swift-test.sh) (`--prebuild-only`), and runs all 23 shell test suites in parallel (scheduled longest-first to minimize tail latency):

| Suite | Coverage |
| --- | --- |
| [`tools/test-verification.sh`](../tools/test-verification.sh) | End-to-end positive and negative fixture verification across contracts, checked/fixed-width integers, bitwise shifts, `Data`, `String`, generics, `where` clauses, structs, enums, recursion, optionals, closures, `throws`, `extern`, deterministic emission, and `--output` overwrite protection. |
| [`tools/test-soundness.sh`](../tools/test-soundness.sh) | Soundness regression suite checking fail-closed frontend rejections, SILGen witness-hijack defenses, evaluation-order preservation, `ProofAdditions` bypass attempts, `dafny audit` reconciliation, and Dafny proof-obligation failures. |
| [`tools/test-conformance.sh`](../tools/test-conformance.sh) | Differential Swift-vs-Dafny conformance oracle: runs identical Swift programs through `lemmaswift check` and compiled `swiftc` execution, verifying value agreement, opaque Unicode NFC equality, child-process `SIGTRAP` trap rejection, and anti-vacuity postcondition mutations. |
| [`tools/test-optionals.sh`](../tools/test-optionals.sh) | `Optional` and `T!` runtime and proof behavior (`if let`, `guard let`, `while let`, `??`, chaining, switches, single-evaluation guarantees, and overload/identity refusals) via `run-swift-test.sh`. |
| [`tools/test-root-proof.sh`](../tools/test-root-proof.sh) | Full root workspace verification (`example/Proofs`), freshness checking, and proof-tree drift detection across a multi-file Swift application module. |
| [`tools/test-all-satisfy.sh`](../tools/test-all-satisfy.sh) | Pure inline collection closures (`allSatisfy`, `map`, `filter`, `first(where:)`, `firstIndex(where:)`) in executable bodies and specifications via `run-swift-test.sh`. |
| [`tools/test-compiler-context.sh`](../tools/test-compiler-context.sh) | Multi-file `compilationSources`, `sources` selection, external `-I` modules, Objective-C bridging headers, `stubModules` isolation, `compilerArguments` validation, and dependency freshness tracking. |
| [`tools/test-enums.sh`](../tools/test-enums.sh) | Associated-value, generic, raw-value, and recursive `indirect` enums, exhaustive `switch` statements/expressions, and unsupported pattern refusals via `run-swift-test.sh`. |
| [`tools/test-contains.sh`](../tools/test-contains.sh) | Standard-library `Array.contains`, `contains(where:)`, and `String` containment proofs and structural equality gating via `run-swift-test.sh`. |
| [`tools/test-opaque-types.sh`](../tools/test-opaque-types.sh) | Audited `//@ extern opaque`, `opaque(equatable)`, and `opaque(hashable)` declarations, `swiftc` conformance probes, `Set`/`Dictionary` key gating, and `dafny audit` reconciliation. |
| [`tools/test-structs.sh`](../tools/test-structs.sh) | Stored structs, nested value types, memberwise and reordered initializers, copy-in/copy-out field mutations, cross-file translation, and refusal boundaries via `run-swift-test.sh`. |
| [`tools/test-untyped-throws.sh`](../tools/test-untyped-throws.sh) | Untyped `throws` (`any Error` / `SwiftAnyError`), typed-to-untyped error widening, mutating throwing methods, `try`, `try?`, `do`/`catch`, `//@ extern` error initializers, and zero-unexpected-axiom `dafny audit` checks. |
| [`tools/test-annotations.sh`](../tools/test-annotations.sh) | `//@` trivia attachment, orphan/duplicate diagnostics, shadow helper generation (`__lemma_` non-leakage), `//@ opaque` + `//@ pure` rules, and `lemmaswift extract` JSON schema v1 output. |
| [`tools/test-pairs.sh`](../tools/test-pairs.sh) | Cross-language paired fixture comparison between `lemmaswift` and LemmaScript `0.6.1` (`LSC` or isolated temporary `npm` package) on shared integer and array verification cases. |
| [`tools/test-radix-closures.sh`](../tools/test-radix-closures.sh) | End-to-end `Int(_:radix:)` / fixed-width radix parsing under `asciiNoCR` and `swiftChecked`, plus fail-closed rejection of non-constant radices inside collection closures. |
| [`tools/test-workspace-proof.sh`](../tools/test-workspace-proof.sh) | Configured workspace lifecycle with real Dafny: nested/quoted paths, `dfyconfig.toml` escaping, `ProofMerge` preservation across `regen` and `check`, checkout relocation freshness, and staged failure diagnostics. |
| [`tools/test-tutorial.sh`](../tools/test-tutorial.sh) | Extracts and verifies code blocks, `lemmaswift.toml` files, authored proofs, and Swift harnesses directly from the published Markdown tutorials under `site/src/content/docs/tutorials/`. |
| [`tools/test-text.sh`](../tools/test-text.sh) | `TextProfile` (`asciiNoCR` and `opaque`) unit and Dafny verification/audit tests, confirming NFC literal normalization, capability gating, and zero audit findings. |
| [`tools/test-ls-b18.sh`](../tools/test-ls-b18.sh) | Constrained extensions with concrete same-type `where` clauses, tuple switches, fixed-width ASCII integer parsing bounds, and `opaque` text-profile rejection of `asciiNoCR`-only operations. |
| [`tools/test-naming.sh`](../tools/test-naming.sh) | Isolated `DafnyNameAllocator` tests covering Dafny reserved words (including `array2`..`arrayN` and `bv0`..`bvN`), shadowed locals, Unicode fallbacks, and `_pure` / `_ensures` companion collision avoidance. |
| [`tools/test-nominals.sh`](../tools/test-nominals.sh) | Isolated `NominalCatalog` + SourceKit tests checking compiler USR identities, nested types, extensions, `Equatable`/`Hashable` witness detection, and unsupported-nominal refusals. |
| [`tools/test-fixtures.sh`](../tools/test-fixtures.sh) | `lemmaswift bindings` JSON determinism, UTF-8 byte-offset accuracy on non-ASCII sources, overload USR disambiguation, and CLI argument error handling. |
| [`tools/test-workspace.sh`](../tools/test-workspace.sh) | Isolated `config.swift`, `ProofAdditions`, `ProofMerge`, and workspace write/manifest contract tests (`workspace-contract-tests.swift`) independent of Swift frontend translation. |
