# Design: Flat Compiler-Backed Architecture

> **Status:** Implemented  
> **Reference:** [CODEBASE_MAP.md](CODEBASE_MAP.md), [SEMANTIC_TRANSLATION.md](SEMANTIC_TRANSLATION.md), [DIAGNOSTICS.md](DIAGNOSTICS.md)  
> **Implementation:** [`tools/src/Compiler/sourcekit.swift`](../tools/src/Compiler/sourcekit.swift), [`tools/src/Compiler/spec.swift`](../tools/src/Compiler/spec.swift), [`tools/src/Compiler/annotations.swift`](../tools/src/Compiler/annotations.swift), [`tools/src/Frontend/extract.swift`](../tools/src/Frontend/extract.swift), [`tools/src/Frontend/resolve.swift`](../tools/src/Frontend/resolve.swift), [`tools/src/Compiler/resolve-specs.swift`](../tools/src/Compiler/resolve-specs.swift), [`tools/src/Core/ir.swift`](../tools/src/Core/ir.swift)  
> **Tests:** [`tools/check.sh`](../tools/check.sh), [`tools/test-compiler-context.sh`](../tools/test-compiler-context.sh), [`tools/test-annotations.sh`](../tools/test-annotations.sh), [`tools/test-naming.sh`](../tools/test-naming.sh)

---

## 1. Motivation: Why LemmaSwift Replaced Its Custom Resolver

An earlier multi-target `toolchain/` implementation (preserved in [archive/DESIGN_PRE_MIGRATION.md](archive/DESIGN_PRE_MIGRATION.md)) parsed Swift with SwiftSyntax and ran a hand-written semantic resolver over raw ASTs. That architecture hit a fundamental soundness ceiling:

- Swift overload resolution, implicit conversions, contextual member lookup (`.case`, `.staticProp`), `typealias` expansion, generic substitution, and operator precedence depend on the full Swift typechecker.
- Re-implementing even a fraction of `swiftc`'s typechecker risks silently proving a *different* overload or type than Swift actually compiles.

The current flat `tools/` verifier resolves this by splitting authority cleanly:

1. **Swift's official toolchain owns syntax and static semantics:** `SwiftParser` / `SwiftSyntax` / `SwiftOperators` parse and fold source structure; `swiftc -typecheck` and in-process `sourcekitdInProc` supply canonical types, resolved declaration USRs, overload choices, and conformance checks.
2. **LemmaSwift owns the verification boundary and translation:** checking whether each compiler-resolved Swift construct has a faithful Dafny model, enforcing purity/mutation/numeric/text rules, building Verification IR, and emitting Dafny.
3. **Dafny 4.11 owns deductive verification and audit:** discharging contracts and safety obligations, and reporting every trust boundary (`{:axiom}` / `assume {:axiom}`) via `dafny audit`.

---

## 2. End-to-End Translation Pipeline

```text
lemmaswift.toml + selected Swift source files (+ compilationSources + stubModules)
    │
    ├── 1. SwiftCompiler.typecheck         (matching swiftc -typecheck; compile stubModules to temp -I)
    ├── 2. SwiftSyntax + Annotations       (attach //@ directives by syntax position; diagnose orphans)
    ├── 3. SpecificationSource synthesis   (rewrite //@ clauses into pure Swift __lemma_* helper funcs)
    ├── 4. CompilerSession (sourcekitd)    (index USRs, cursor symbols, canonical expression types;
    │                                       validate UTF-8 snapshots before & after every query)
    ├── 5. NominalCatalog & NominalModels  (resolve structs/enums, constructors, synthesized Equatable/Hashable)
    ├── 6. Translation → Verification IR   (extract/resolve/expressions/statements with typed BuiltinOp)
    ├── 7. DafnyLowering & Emission        (ANF lowering, DafnySupportNeeds, on-demand support, .dfy.gen)
    └── 8. Workspace Staging & ProofMerge  (merge authored .dfy additions, run dafny verify, atomic commit)
```

---

## 3. Core Architectural Invariants

### 3.1 Toolchain Pairing via `dladdr` (`sourcekit.swift`)

`SwiftCompiler.executable()` locates the loaded `sourcekitd_initialize` symbol at runtime via `dladdr` and resolves `swiftc` from the exact same toolchain directory. This eliminates subtle ABI/SDK/stdlib drift where `swiftc` on `PATH` comes from a different Xcode or Swift release than `sourcekitdInProc.framework`.

`SwiftCompiler.validateIntegerTarget` additionally verifies that any custom `-target` compiler argument specifies a 64-bit architecture whenever `Int` is modeled as 64-bit.

### 3.2 Immutable Source Snapshots (`CompilerSession`)

SourceKit queries operate on UTF-8 byte offsets. If a source file changed on disk between `SwiftParser` parsing and a `sourcekitd` cursor/type query, byte offsets would silently misalign and bind the wrong expression.

`CompilerSession` hashes every source buffer at session start and re-validates snapshots (`validateSnapshot()`) across compiler queries; any mismatch fails closed rather than reading stale offsets.

### 3.3 Compiler-Checked Specifications (`SpecificationSource` in `resolve-specs.swift`)

Rather than writing a separate typechecker and scope resolver for `//@ requires`, `//@ ensures`, `//@ invariant`, `//@ decreases`, `//@ assert`, `//@ assume`, and `//@ ghost`, LemmaSwift synthesizes temporary Swift helper functions inside a shadow copy of the source (`SpecificationSource`):

1. [`spec.swift`](../tools/src/Compiler/spec.swift) folds operators and rewrites the small proof-dialect extensions (`==>`, `<==>`, `\result`, `\old(...)`, `\index`, `forall(i: int, ...)`, `exists(...)`, `perm(a, b)`) into valid Swift expressions calling typed placeholder stubs.
2. `SpecificationSource` places each helper inside the exact enclosing nominal/extension/generic scope (using `NestedTypeScopeTable` to preserve unqualified ancestor-sibling nested types) and injects the enclosing parameters, local variables in scope at that statement/loop, and `\result` (typed as `Result<T, E>` or `Result<T, any Error>` on throwing functions).
3. `swiftc` and `sourcekitd` typecheck the synthesized helpers alongside the real Swift code. `ProofContext` maps the compiler-resolved USRs and expression types back to source bindings.

**Why this matters:** Specifications automatically inherit Swift's exact scoping, generics, `typealias`es, overload resolution, argument labels, and type checking (for instance, `switch \result` exhaustiveness in `//@ ensures` is checked by `swiftc` itself).

### 3.4 Fail-Closed Semantic Authority

Two complementary fail-closed rules govern every frontend file:

- **Missing compiler fact = hard error:** If SourceKit returns no canonical type or USR for an expression, declaration, or call target, LemmaSwift throws a source-located `TranslationError` instead of falling back to spelling heuristics.
- **Swift acceptance ≠ verification soundness:** Every compiler-resolved symbol (stdlib operator, Foundation method, nominal initializer, protocol conformance, macro) must explicitly match a modeled rule in `types.swift`, `nominals.swift`, `expressions.swift`, `expressions-stdlib.swift`, or `statements.swift`. Unmodeled overloads, effects (`async`, `rethrows`), reference storage, and custom `==` are rejected fail-closed.

### 3.5 Typed Verification IR and Source-Located Diagnostics (`ir.swift`)

- **Typed `BuiltinOp`:** All modeled primitive, numeric, bitwise, string, collection, `Data`, `Range`, and `Result` operations use a closed `enum BuiltinOp` rather than untyped strings, ensuring exhaustive handling across `dafny.swift`, `dafny-support.swift`, and `transform.swift`.
- **Source locations:** Every `TranslationError` attaches the Swift `file:line:column` of the offending `SyntaxProtocol` node when available, and workspace verification maps staged Dafny failures back to `proofRoot` and the enclosing Swift declaration ([DIAGNOSTICS.md](DIAGNOSTICS.md)).
- **Deterministic naming (`DafnyNameAllocator`):** Swift USRs map deterministically to collision-free, keyword-escaped Dafny identifiers (guarding all Dafny reserved words including `old`, `opaque`, `opened`, `reveal`, etc.) so refactoring unrelated declarations does not scramble proof anchors.

---

## 4. Flat Single-Target Package Structure

All production Swift code lives in 20 responsibility-focused files in [`tools/src/`](../tools/src/) inside a single executable target ([`tools/Package.swift`](../tools/Package.swift)), avoiding cross-target serialization boilerplate and keeping `swift build --package-path tools` fast. See [CODEBASE_MAP.md](CODEBASE_MAP.md) for the per-file inventory.
