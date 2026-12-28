# LemmaSwift codebase map

This map describes the layered `tools/` implementation.
[SEMANTICS.md](SEMANTICS.md) defines the semantic contract and trust model;
[SUBSET.md](SUBSET.md) lists current source-to-proof support and exclusions.
Language support requires a complete source-to-proof translation, not just a
model, catalog, or unit test.

## Where the code lives

The executable package is [tools/Package.swift](../tools/Package.swift).
Production Swift files are organized into five dependency-layered directories
under `tools/src/` (`Core/` -> `Trust/` -> `Compiler/` -> `Frontend/` -> `CLI/`);
fixtures live together in `tools/fixtures/`.

### Layer 1: `tools/src/Core/` (Verification IR, Builtin Contracts, & Dafny Backend)

| File | Responsibility |
|---|---|
| [Core/ir.swift](../tools/src/Core/ir.swift) | Verification types, typed `BuiltinOp` opcodes, declarations, expressions, statements, and source-located diagnostics. |
| [Core/builtins.swift](../tools/src/Core/builtins.swift) | Single exhaustive source of truth (`BuiltinDescriptor` + `executablePreconditions`) for all 120 `BuiltinOp` contracts (arity, evaluation policy, `Data` index contract, support needs, text-profile requirements, closure totality, and executable Dafny safety assertions) plus pre-emission `validateVerificationFunctions` IR invariant checks. |
| [Core/text.swift](../tools/src/Core/text.swift) | String-profile admission (`asciiNoCR` and `opaque`), profile capability gating, and Dafny text-model support. |
| [Core/dafny-support.swift](../tools/src/Core/dafny-support.swift) | Collect module support needs (`DafnySupportNeeds`) and emit on-demand `__LemmaSwiftSupport.dfy` models (zero hidden axioms). |
| [Core/dafny.swift](../tools/src/Core/dafny.swift) | Emit Dafny declarations, expressions, contracts, pure logical bodies, and invoke Dafny verification. |
| [Core/transform.swift](../tools/src/Core/transform.swift) | Lower executable bodies (including closure runtime checks and `SwiftTextIndex` origin tracking) and maintain the distinction between execution and logical expressions. |

### Layer 2: `tools/src/Trust/` (Workspace Governance & Proof-Additions Gate)

| File | Responsibility |
|---|---|
| [Trust/proof_additions.swift](../tools/src/Trust/proof_additions.swift) | Full Dafny lexer and additions-only proof validator: verifies kept baseline lines token-for-token, rejects bypass attributes/keywords, guards generated headers/bodies, and reconciles `dafny audit` output against Swift-emitted axioms. |
| [Trust/workspace.swift](../tools/src/Trust/workspace.swift) | Module source selection, fresh rendering, additions-only proof merging, manifest hashes, freshness, verification staging, and write planning. |

### Layer 3: `tools/src/Compiler/` (Official Swift Compiler, SourceKit, & Spec Helpers)

| File | Responsibility |
|---|---|
| [Compiler/sourcekit.swift](../tools/src/Compiler/sourcekit.swift) | Official compiler invocation, SILGen witness-table oracle, and in-process `sourcekitd` requests; index, cursor identities, canonical type facts, and source-snapshot guards. |
| [Compiler/spec.swift](../tools/src/Compiler/spec.swift) | Official Swift parsing/operator folding and the small proof-dialect rewrite into compiler-checkable Swift. |
| [Compiler/annotations.swift](../tools/src/Compiler/annotations.swift) | Attach `//@` annotations using SwiftSyntax positions and diagnose misplaced/unconsumed annotations. |
| [Compiler/resolve-specs.swift](../tools/src/Compiler/resolve-specs.swift) | Synthesize compiler-checked specification helpers (`SpecificationSource`, `ProofContext`, `NestedTypeScopeTable`) and map compiler bindings and offset-keyed ghosts back to source. |

### Layer 4: `tools/src/Frontend/` (Swift-to-IR Translation)

| File | Responsibility |
|---|---|
| [Frontend/extract.swift](../tools/src/Frontend/extract.swift) | Select declarations and check source syntax against the verification boundary. |
| [Frontend/nominals.swift](../tools/src/Frontend/nominals.swift) | Catalog compiler-bound local structs/enums, members, cases, and extensions; validate structural shape and synthesized `Equatable`/`Hashable`/`RawRepresentable` boundaries. |
| [Frontend/types.swift](../tools/src/Frontend/types.swift) | Convert compiler-reported types into verification types and build `NominalModels` datatype descriptions with SILGen witness verification. |
| [Frontend/expressions.swift](../tools/src/Frontend/expressions.swift) | Translate core compiler-typed Swift expressions (references, calls, member access, subscripts, literals, nominals, operators, quantifiers) into IR. |
| [Frontend/expressions-stdlib.swift](../tools/src/Frontend/expressions-stdlib.swift) | Encapsulated evaluation-preserving stdlib lowering combinators (`MatchedMemberCall`, `evalInOrder`, `emitBuiltin`, `withOrderedClosedRange`) plus standard-library, Foundation (`Data`, `UUID`, `String`, `Range`), collection-closure, `try`/`Result`, and allowlist-validated ignored `//@ extern` arguments. |
| [Frontend/statements.swift](../tools/src/Frontend/statements.swift) | Translate statements, local state, loops, `do`/`catch`, conditionals, mutations, unified struct/enum/Data initializer delegation, local functions, and `reduce` desugaring. |
| [Frontend/statements-switch.swift](../tools/src/Frontend/statements-switch.swift) | Translate exhaustive `switch` statements/expressions, tuple-pattern switches, and `if case`/`guard case` pattern matching. |
| [Frontend/resolve.swift](../tools/src/Frontend/resolve.swift) | Coordinate module sessions, source-backed declaration/signature facts, unified per-field initializer lowering (`lowerInitializerBody`), `stubModules` isolation, and module translation into verification IR. |

### Layer 5: `tools/src/CLI/` (Entry Point, Configuration, & Extract Export)

| File | Responsibility |
|---|---|
| [CLI/cli.swift](../tools/src/CLI/cli.swift) | Commands, arguments, single-file output, and workspace dispatch. |
| [CLI/config.swift](../tools/src/CLI/config.swift) | `lemmaswift.toml`, configuration discovery, module roots, and defaults. |
| [CLI/extract-export.swift](../tools/src/CLI/extract-export.swift) | `extract` command JSON export of candidate verified callables, owners, and contracts. |

The small [sourcekit/](../tools/sourcekit/) directory exposes the official
sourcekitd C API to Swift.

## How source becomes a proof

```text
configuration + selected module files
    |
    +-- SwiftParser / SwiftSyntax / SwiftOperators: source structure
    +-- matching swiftc + SourceKit: checked types and declaration identities
    |
supported-semantic checks + contract binding
    |
verification IR
    |
Dafny rendering + merged authored proof additions
    |
Dafny verification in a fresh staging directory
    |
planned .dfy.gen / .dfy / project / manifest writes
```

An ordinary configured `check` verifies the newly rendered, merged artifacts
before committing planned writes. `regen` and explicit emit-only modes generate
artifacts without claiming that Dafny accepted them. `freshness` renders again
and compares against recorded artifacts; it does not treat old `.dfy` files as
the meaning of current Swift.

`.dfy.gen` is the generated baseline. `.dfy` may also contain authored proof
additions. The workspace rejects deletion or replacement of baseline lines,
and rejects ambiguous merge anchors rather than guessing where proof text belongs.

## Responsibilities of Swift, LemmaSwift, and Dafny

Swift's official tools own lexical and syntactic analysis, source name binding,
overload selection, inferred expression/variable types, and typechecking.
Compiler facts are tied to source snapshots and a matching compiler/SDK configuration.
The implementation must fail when the required fact is unavailable; a missing
fact is not permission to infer the Swift meaning from spelling.

`translateSource` and `translateModule` typecheck the original Swift, then add
temporary specification helpers. `CompilerSession` obtains types and declaration
identities from SourceKit. `ProofContext` connects helper bindings to source
variables, and `ExpressionTranslator` builds verification IR. The backend emits
Dafny, and `check` verifies its proof obligations.

LemmaSwift owns the translation contract: which compiler-checked Swift behaviors
have a faithful verification model, mutation/purity restrictions, numeric and
text profiles, `//@` semantics, IR construction, and Dafny lowering. Swift
accepting a program does not establish that its behavior is modeled in Dafny.

For example, `NominalCatalog` stores source shape under compiler USRs. It does
not choose an initializer by matching names or argument labels: SourceKit supplies
the selected initializer, then LemmaSwift checks whether its behavior is supported.
Similarly, Swift determines that a parameter has type `LapRecord`.
`NominalModels` then checks whether its stored fields can be modeled and builds
the datatype description used by the Dafny generator. Models are built as types
are used, including types needed by their fields; this is not Swift type inference.
For enums, the same cache builds one constructor per compiler-bound case.
Recursive fields use a type-ID reference while that model is still being built;
only completed datatype descriptions are emitted. Swift checks storage legality,
and Dafny checks whether the inductive datatype has finite instances. The cache
does not implement its own inhabitability solver.
`statements.swift` binds switch payload locals and checks case coverage;
`transform.swift` emits the executable match, while `dafny.swift` can derive
its pure logical expression. Synthesized `Equatable`/`Hashable` checks in
`nominals.swift` gate struct/enum `==` and `Set`/`Dictionary` membership so
custom `static func ==` or `hash(into:)` implementations are never silently
treated as structural equality.

For Swift.Optional, `types.swift` maps the compiler type to the existing
`.optional` IR type. `expressions.swift` recognizes standard-library cases and
initializers, nil comparisons, wrapping, unwrapping, and nil coalescing.
Compiler-bound `T!` declarations authorize implicit unwrapping at uses that
require their payload type. Nil coalescing, optional chaining, bindings, and
optional switches produce `.optionalMatch` IR: one input, a payload binding,
and present/absent branches. The branch bodies are expressions or statement
lists. `transform.swift` uses one executable lowering routine for both forms,
evaluating the input once and binding its payload only in the present branch.
`dafny.swift` renders the same split for contracts and pure logical bodies.
A guard's remaining statements stay in its successful branch, retaining both
scope and original source offsets. Forced unwraps remain payload reads with
Dafny proof obligations; they do not introduce a fallback branch.
Optional while conditions run inside the loop, binding on each iteration and
breaking on failure. Dafny checks payload access, invariants, and termination.

## Binding reports

For the `bindings` command, `CompilerBindings.load` typechecks the source and
validates the session snapshot before publishing its report.

## Useful checks

[tools/check.sh](../tools/check.sh) is the flat tool gate; see
[tools/README.md](../tools/README.md) for the supported commands and current
integration status.

Two focused checks intentionally run independently of the complete translator:

- [test-workspace.sh](../tools/test-workspace.sh) tests configuration, selection,
  merge/freshness behavior, and pre-write guards with a deterministic renderer
  stub. It does not prove Swift programs.
- [test-nominals.sh](../tools/test-nominals.sh) tests real SourceKit identities,
  structural constructors, nested types, extensions, and refusal boundaries.
  This runner currently uses the macOS Xcode toolchain.

[test-structs.sh](../tools/test-structs.sh) additionally exercises real translation
and Dafny verification for cross-file records and constructor argument order,
plus unsupported-operation and ambiguous-identity refusals.
[test-enums.sh](../tools/test-enums.sh) checks enum execution, rejected patterns
and operations, payload proof failures, and cross-file recursive enum/record proofs.
[test-optionals.sh](../tools/test-optionals.sh) checks optional runtime behavior,
overload/identity refusals, cross-file proofs, and one-time operand evaluation.
[test-verification.sh](../tools/test-verification.sh) also checks recursive-value
proofs and requires Dafny rejection of ungrounded types, non-decreasing recursion,
and false contracts.

Feature coverage needs source-to-Dafny positive and negative tests.
Isolated component checks do not establish application-level verification.
