# LemmaSwift tools

One SwiftPM executable target (`lemmaswift`), organized into five explicit
dependency layers under `tools/src/` (`Core/` -> `Trust/` -> `Compiler/` ->
`Frontend/` -> `CLI/`), paired with focused fixtures and shell test suites.
See [SEMANTICS.md](../Docs/SEMANTICS.md) for the formal proof claim and trust
model, and [ARCHITECTURE.md](../Docs/ARCHITECTURE.md) for the full pipeline,
codebase map, and diagnostics guide.

## Where the code lives

| Layer / File | Responsibility |
| --- | --- |
| `src/Core/ir.swift` | Verification types, typed `BuiltinOp` opcodes, `isPureAtomic`, IR nodes, unified walkers, and source-located diagnostics |
| `src/Core/builtins.swift` | Exhaustive `BuiltinDescriptor` contracts + `executablePreconditions` for all 121 `BuiltinOp`s and pre-emission `validateVerificationFunctions` IR invariant gate |
| `src/Core/text.swift` | Text profiles (`asciiNoCR`, `opaque`) and Dafny text-model emission |
| `src/Core/dafny.swift`, `src/Core/dafny-support.swift` | Emit Dafny declarations, pure logical bodies, on-demand axiom-free support library, and invoke `dafny` |
| `src/Core/transform.swift` | Lower executable bodies, closure safety blocks, and `SwiftTextIndex` provenance tracking |
| `src/Trust/proof_additions.swift` | Full Dafny lexer, additions-only proof gate, and line-level `dafny audit` reconciliation |
| `src/Trust/workspace.swift` | Workspace rendering, three-way proof merging, freshness, staged verification, rich failed-proof diagnostics, and atomic manifest commits |
| `src/Compiler/sourcekit.swift` | Toolchain-paired `swiftc` + in-process `sourcekitd`, cached queries, SILGen structural witness oracle, and snapshot validation |
| `src/Compiler/annotations.swift`, `src/Compiler/spec.swift`, `src/Compiler/resolve-specs.swift` | Attach `//@` trivia, rewrite specification notation, and synthesize/bind single-parse compiler-checked spec helpers |
| `src/Frontend/extract.swift`, `src/Frontend/nominals.swift`, `src/Frontend/types.swift` | Declaration selection, nominal catalogs, structural `Equatable`/`Hashable` gating, and verification type mapping |
| `src/Frontend/expressions.swift`, `src/Frontend/expressions-stdlib.swift` | Core and stdlib/Foundation expression translation via evaluation-preserving `MatchedMemberCall`/`evalInOrder`/`emitBuiltin` combinators, closures, `try`/`Result`, and allowlist-validated ignored `//@ extern` arguments |
| `src/Frontend/statements.swift`, `src/Frontend/statements-switch.swift`, `src/Frontend/resolve.swift` | Statements, loops, mutations, `do`/`catch`, switches, unified per-field initializers, `stubModules` isolation, and module coordination |
| `src/CLI/cli.swift`, `src/CLI/config.swift`, `src/CLI/extract-export.swift` | CLI dispatch, `lemmaswift.toml` configuration, and JSON extract export |

All five layer directories compile into the single `LemmaSwiftTools` executable
target. `tools/sourcekit` contains only the C interoperability header and module
map. Tests and source fixtures live in `tools/test-*.sh` and `tools/fixtures/`.

## Who decides what Swift means?

```text
Swift source + //@ annotations
  -> SwiftParser / SwiftSyntax / SwiftOperators
  -> swiftc typecheck + SourceKit identities and types
  -> supported verification IR
  -> Dafny obligations
  -> dafny verify
```

The Swift toolchain owns parsing, operator precedence, overload selection,
shadowing, name binding, and inferred types. Compiler USRs identify declarations
and references; LemmaSwift has no replacement name-search fallback. Missing or
conflicting compiler evidence is an error.

LemmaSwift still owns the verification subset, Swift-to-Dafny semantic models,
annotation interpretation, IR construction, and proof-file handling. A successful
Swift typecheck is necessary, but does not by itself establish a faithful Dafny
translation.

## Annotations and contracts

`annotations.swift` reads directives from SwiftSyntax trivia and validates their
placement. Function directives can appear immediately before a function or at
the start of its body. Statement assertions/assumptions and loop
invariants/decreases attach to their corresponding syntax.

```swift
//@ verify
//@ requires value >= 0
//@ requires value <= 100
//@ ensures \result == value + 1
func increment(_ value: Int) -> Int {
  return value + 1
}
```

Contract translation follows four steps:

1. `resolve.swift` checks the original program with `swiftc -typecheck`, once
   per module.
2. `spec.swift` rewrites `\result`, implication/equivalence, and supported typed
   quantifiers into Swift expressions. `resolve.swift` places them in temporary
   helpers alongside a copy of the original source.
3. `CompilerSession` queries SourceKit for expression types and declaration
   identities. `ProofContext` maps helper bindings to the original parameters,
   locals, and result; `ExpressionTranslator` builds verification IR.
4. The Dafny backend emits the IR as a program and checks its contracts and
   safety obligations when running `check`.

Swift reports errors in the original program. LemmaSwift reports missing
compiler facts and unsupported expressions during translation. Dafny reports
proof obligations it cannot establish. The supported contract syntax is listed
in [Contracts, ghost state, and workspaces](../Docs/SUBSET.md#contracts-ghost-state-and-workspaces).

Contracts use mathematical integer arithmetic. Both direct-file checks and
configured modules default to `swiftChecked`, modeling executable Swift
arithmetic as checked 64-bit `Int` operations; configured modules may opt into
unbounded `Int` with `integerModel = "mathematical"`. Preconditions and
assumptions are proof premises, not runtime checks inserted into the source.

## Dafny names

Compiler identities remain the keys for declarations and references. Source
spellings are only preferred output names: the backend escapes them, then uses
one collision-checking allocator for visible globals and a separate copy for
each function's parameters, locals, and generated bindings. A configured module
uses the same global declaration order in every emitted file. Unicode fallback
names and numeric suffixes do not include temporary compiler paths.

This preserves shadowing without capture: outer `x`, outer `x_2`, and inner `x`
can become `x`, `x_2`, and `x0`. Each base name has its own independent suffix
counter (results allocate `res0` before body binding, temporaries start at `tmp1`,
quantifier binders use `q`/`i`, and module datatypes/opaque types are emitted in
canonical `(name, id)` order), so adding an unrelated local or type does not
renumber unrelated bindings elsewhere in a method or module. Source names stay
readable when available. Pure companions also participate in allocation. When
generated names do change, use `regen` (or `check --emit-only`) and explicitly
port additions if a merge conflicts; do not delete authored proofs to refresh them.

## Supported source

For the authoritative acceptance matrix and explicit fail-closed boundaries—covering
free and value-type methods, verified custom and delegating `init`/`init?`/`init!`
initializers, `//@ extern` and `//@ extern opaque(...)` boundaries, `Equatable`/`Hashable`
generics and extensions, checked integers and bitwise operations, `Foundation.Data`
and `UUID`, `String` (`asciiNoCR` and `opaque`), `Optional` (`fixtures/optionals.swift`),
`Result<T, E>` and typed/untyped `throws`, `Array`/`Set`/`Dictionary` and pure inline
collection closures, stored `struct`s (`fixtures/structs.swift`), and `enum`s including
fixed-width/integer/`String` raw-value and `indirect` recursive datatypes
(`fixtures/enums.swift`, `fixtures/recursive-nominals.swift`)—see
[SUBSET.md](../Docs/SUBSET.md). For how each subsystem is modeled in IR and Dafny,
see [DESIGN.md](../Docs/DESIGN.md).

Configured workspaces collect complete modules, support standalone `proofFiles`,
and preserve authored proof additions. Resolve regeneration conflicts while
preserving those additions and source contracts. Test coverage is described below.

### Compilation context

Tell LemmaSwift what to verify and what Swift needs to compile it:

- `sources`: files containing the `//@ verify` functions you want to verify.
- `compilationSources`: all Swift files needed to compile those files, including support code.
- `stubModules`: optional `["ModuleName:relative/path/Stub.swift"]` entries for unreached third-party imports, compiled into isolated `.swiftmodule`s with fail-closed guardrails (see [DESIGN.md](../Docs/DESIGN.md#external-boundaries-opaque-types-and-stub-modules)).
- `compilerArguments`: build settings such as the SDK, target, and library search paths.
- `dependencies`: additional headers or generated files to track for freshness.

```toml
version = 1
[[modules]]
name = "AppCore"
sourceRoot = "Sources"
proofRoot = "Proofs/AppCore"

sources = ["Selected.swift"]
compilationSources = ["Selected.swift", "Support.swift"]
compilerArguments = ["-I", "Build/Modules"]
dependencies = ["Sources/Headers"]
```

Swift checks all compilation files. LemmaSwift verifies only the selected functions.

If `compilationSources` is omitted, it uses `sources`. If both are omitted,
LemmaSwift uses every Swift file under `sourceRoot`. Source entries can name files
or directories relative to `sourceRoot`; other paths are relative to the
configuration directory. Include every selected source in `compilationSources`.

Use the settings from your actual build. LemmaSwift passes the same settings to
Swift and SourceKit, and tracks input changes through `freshness`.

Build your libraries with Xcode or SwiftPM first, then point LemmaSwift at their artifacts.

## Build and check

The package requires macOS 14 or later. The exercised environment is Apple
Swift 6.3.2 on arm64 macOS with Xcode 26.5 and Dafny 4.11.0.
SwiftSyntax is pinned to 603.0.2. Select the matching Xcode toolchain with
`xcode-select`; SourceKit and the compiler must come from that installation.
Linux linking support exists but has not been validated.

```sh
./tools/check.sh
swift run --package-path tools lemmaswift extract tools/fixtures/contracts.swift
swift run --package-path tools lemmaswift gen tools/fixtures/contracts.swift
swift run --package-path tools lemmaswift check tools/fixtures/contracts.swift
swift run --package-path tools lemmaswift bindings tools/fixtures/bindings.swift
swift run --package-path tools lemmaswift check --config lemmaswift.toml
```

`extract` and `bindings` report syntax/compiler evidence, not proof results.
The built executable is `tools/.build/debug/lemmaswift`; use
`swift build --package-path tools --show-bin-path` to get its absolute directory.
`gen` translates; `check` also verifies. For unconfigured source files,
`--output new-file.dfy` refuses an existing file and publishes checked output
only after proof succeeds. Paths belonging to a configured module select that
module. `regen`, `freshness`, and `proof-paths` operate on configured workspaces.

`check.sh` builds and runs compiler-binding, verification, soundness regression
(`test-soundness.sh`), Swift-vs-Dafny differential conformance (`test-conformance.sh`,
verifying exact value agreement, opaque Unicode NFC, child-process `SIGTRAP` trap
conformance, and anti-vacuity mutations), tutorial verification (`test-tutorial.sh`),
backend-naming, annotation, workspace, nominal-catalog, struct/enum-integration,
text-model, and paired LemmaScript tests.
The contains, all-satisfy, struct, enum, optional, and annotation scripts share `run-swift-test.sh`
for compiler setup, linking, and temporary-executable cleanup. It takes fixture
filenames followed by optional `--` runtime arguments; the test cases stay in
`fixtures/`. Tests of isolated components keep their smaller source sets.
Workspace filesystem tests use a stub renderer. Configured-proof and compiler-context
tests exercise the real complete-module renderer and Dafny, including nested paths,
proof preservation, imports, bridging headers, source selection, and freshness.
Struct/enum-integration tests also use real Dafny. The shell tools require Bash and jq;
proofs require Dafny; the default paired reference also requires Node and npm.

The root `example/Proofs` workspace verifies `WordRules.attemptNumber` with all
19 compilation sources. On the tested toolchain, run
`scripts/lemmaswift-check.sh lemmaswift.toml` to check freshness
before verification and reject proof-tree drift. The configuration base is
recorded as `.` so a different checkout path alone does not make this workspace
stale; external compiler, SDK, and dependency identities remain tracked.

CI runs the focused suite and builds the Swift examples and Wordle app.
It does not verify `examples/lemmaswift.toml`, which configures legacy modules
with unsupported `textProfile` names (`utf8Bytes`, `unicodeNFC`, `grapheme`) and
an unlabeled struct initializer call in a contract; see
[`examples/README.md`](../examples/README.md). Use the fixture commands above
for a first check. Building the examples is not proof of their contracts.

The paired reference is **LemmaScript 0.6.1**, installed in an isolated temporary
project with lifecycle scripts disabled. No global installation is changed.
`LSC=/absolute/path/to/lsc` overrides the reference;
`LEMMASWIFT=/absolute/path/to/lemmaswift` selects an existing executable.

Paired tests compare proof outcomes for small-range integer-valued JavaScript
numbers and dense arrays. They do not establish equivalence for floating point,
sparse arrays, Unicode strings, or all generic programs.
