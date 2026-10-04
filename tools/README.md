# Flat LemmaSwift tools

One executable, flat Swift source files, flat fixtures, and shell test entry
points, following [LemmaScript's tools](https://github.com/midspiral/LemmaScript/tree/main/tools).
Related code stays together. There is no file-length limit, file-count budget,
or modularity gate.

## Where the code lives

| File | Responsibility |
| --- | --- |
| src/cli.swift | Commands, arguments, output, and direct-file checks |
| src/annotations.swift | Read and attach `//@` directives using SwiftSyntax trivia |
| src/extract.swift | Select declarations and reject unsupported source syntax |
| src/spec.swift | Rewrite specification-only notation into Swift expressions |
| src/sourcekit.swift | Invoke the toolchain, query SourceKit, and preserve compiler evidence |
| src/resolve.swift | Translate a file or module; bind compiler-checked contracts to source |
| src/types.swift | Map compiler types into supported verification types |
| src/nominals.swift | Inspect compiler-identified nominal declarations and constructors |
| src/expressions.swift, src/statements.swift | Translate supported Swift expressions and bodies |
| src/ir.swift | Verification expressions, statements, types, and functions |
| src/transform.swift | Lower executable bodies and proof obligations |
| src/dafny.swift | Emit Dafny declarations, support operations, and run the verifier |
| src/text.swift, src/unicode.swift | Text profiles, pinned Unicode evidence, and text emission |
| src/config.swift, src/workspace.swift | Project configuration, proof merging, freshness, and file writes |

All these files are directly inside `tools/src`; they are not separate modules.
`tools/sourcekit` contains only the C interoperability header and module map.
`tools/resources` holds pinned Unicode data. Tests and source fixtures live in
`tools/test-*.sh` and the flat `tools/fixtures` directory.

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
in [Contracts and trust](../Docs/SUBSET.md#contracts-and-trust).

Contracts use mathematical integer arithmetic. Direct-file checks model
executable Swift arithmetic as checked 64-bit Int operations. Configured modules
select their integer model explicitly. Preconditions and assumptions are proof
premises, not runtime checks inserted into the source.

## Optional values

Optional values use Dafny's `Option<T> = None | Some(value: T)` model. The subset
includes creation, `if let` / `guard let` / `while let` bindings, lazy `??`,
optional case patterns, unwrapping, and chaining through supported field and
array reads. Dafny proves payload access is safe where it executes, including
explicit `!` and implicit unwraps of `T!`; no non-nil assumption is added.
Nested optionals remain distinct, and compiler-selected declaration identities
are retained.
See [the optional subset](../Docs/SUBSET.md#optional-values) for limits and
[optionals.swift](fixtures/optionals.swift) for executable/proved examples.

## Inline array callbacks

The connected higher-order subset consists of `Array.contains(where:)`,
`allSatisfy`, `firstIndex(where:)`, `map`, `filter`, and `reduce`, with an inline
one-expression closure. Named or typed parameters, `$0`, optional `return`, and
read-only implicit captures of supported value types are accepted. `reduce`
receives the accumulator as `$0` and the element as `$1`. Callbacks can call selected
`//@ pure` free functions. Compiler evidence distinguishes standard-library
operations from custom overloads and preserves parameter shadowing.

Operations evaluate the receiver and captures once, and visit elements in order.
`contains` and `allSatisfy` stop at the first decisive predicate result;
`firstIndex` returns the least matching index. `map` preserves length and order,
`filter` preserves matching elements and their order, and `reduce` performs a
left fold from its once-evaluated initial value. Result elements and accumulators
can use already-supported types, including generics, optionals, records, and enums.

The backend proves safety along visited paths, including integer checks, array
bounds, optional payload access, and callee preconditions. `map` and `filter`
invoke the callback for every element; reduction obligations follow the actual
accumulator states. Empty arrays do not invoke callbacks: query results are
`false`, `true`, and `nil`, transforms return `[]`, and reduction returns its
initial value.

Dafny uses one recursive search for the three queries, sequence construction for
`map`, and recursive definitions for `filter` and `reduce`. The shared callback
emitter records exact source-safety obligations as ghost proof conditions and
uses the same bindings in logical expressions and executable calls.

Stored/escaping callbacks, throwing closures, explicit capture lists,
captured-variable mutation, general callback statements, operations inside
callbacks, and `reduce(into:)` remain unsupported. Operations can be chained
outside callbacks. Direct calls in specification expressions are unsupported;
contracts can use quantifiers or selected pure functions. See
[the exact subset](../Docs/SUBSET.md#inline-array-callbacks) and
[closures.swift](fixtures/closures.swift). `test-closures.sh` checks real Swift
execution, Dafny result/order/minimality contracts, lazy and eager safety failures,
both integer models, refusals, capture snapshots, cross-file contexts, and
deterministic output.

## Dafny names

Compiler identities remain the keys for declarations and references. Source
spellings are only preferred output names: the backend escapes them, then uses
one collision-checking allocator for visible globals and a separate copy for
each function's parameters, locals, and generated bindings. A configured module
uses the same global declaration order in every emitted file. Unicode fallback
names and numeric suffixes do not include temporary compiler paths.

This preserves shadowing without capture: outer `x`, outer `x_2`, and inner `x`
can become `x`, `x_2`, and `x0`. One increasing counter serves all generated names
in a scope, checking every candidate against names already allocated. Temporaries
use `tmp`, results use `res`, and quantifier binders use `q` or `i`, followed by
the counter. Source names stay readable when available. Pure companions also
participate in allocation. Fresh names can change generated proof text;
use `regen` and explicitly port additions if a merge conflicts. Do not
delete authored proofs to refresh them.

## Basic stored structs

The frontend now connects local, non-generic structs to the existing Dafny
datatype backend. This is a small subset, not general Swift struct support:

- Stored fields may be `Int`, `Bool`, other supported structs/enums, or arrays of those
  types, including optional fields. Nested type declarations and type-only files in a configured module work.
- Parameters, results, local copies, and stored-field reads retain compiler
  identities. Contracts can refer to fields, including `\result.duration`.
- Construction accepts compiler-synthesized memberwise initializers and authored
  initializers that only assign every parameter to one stored field exactly once.
  `.init(...)` is supported. Arguments are evaluated in source order even when an
  authored initializer lists fields in a different order.
- Replacing an entire local record or a local array element is supported. Writing
  `record.field = value`, mutating methods, and property-path updates are not.

```swift
struct LapRecord {
  let section: String
  let tags: [String]
  let duration: Int
}

//@ verify
//@ ensures \result == lap.duration
func readDuration(_ lap: LapRecord) -> Int {
  return lap.duration
}
```

This becomes a Dafny value datatype with `section: SwiftText`,
`tags: SwiftArray<SwiftText>`, and `duration: SwiftInt` fields under the checked
integer model. Swift storage is not flattened into separate arrays or replaced
by a trusted function. Field types retain their text/integer/array domains;
domain-specific invariants still need explicit contracts.

Computed-property access, property observers/wrappers, lazy storage, defaulted or
behavioral construction, generic structs, and reference-valued
fields remain rejected. Record equality is deliberately still rejected, even
for synthesized `Equatable`; structural Dafny equality is not evidence of the
Swift equality operation. Protocol behavior and custom initializer verification
are separate work.

`fixtures/structs.swift` includes a reconstruction of the reported Talk Timer
`LapRecord` failure, nested records, arrays, construction, and copy semantics.
The original report's repro file was unavailable; this is not an application-wide
Talk Timer verification claim. `test-structs.sh` exercises refusal cases and real
cross-file translation followed by Dafny verification.

## Basic enums

Local non-generic enums now use Dafny datatypes with one constructor per case.
For example, `enum TimerAction { case setTime(Int); case reset }` becomes a
datatype equivalent to `setTime(value: SwiftInt) | reset`. Multiple associated
values form the fields of their own case; they are not flattened into a common
payload or integer tag.

The compiler identifies case constructors and switch payload variables.
The frontend supports case construction, exhaustive enum switches, a final
`default`, `let`/`var` payload bindings, and ignored payloads. Payloads can contain
supported records, enums, and arrays, including recursive dependencies.
Nested switches and assertions inside arms are supported. Pure functions can
derive a logical match and prove its agreement with the executable body.
Contracts, assertions, assumptions, and invariants can use an exhaustive switch
as their complete expression. This supplies compiler-bound case predicates and
associated-value bindings without an unguarded payload projection; the backend
emits the same constructor match used for executable switches.

This is not full pattern matching: raw/empty/generic enums,
enum equality, nested/grouped/expression patterns, `where`, `fallthrough`, and
switch-targeted `break` remain rejected. See [SUBSET.md](../Docs/SUBSET.md#enum-sums-and-associated-value-products)
for the precise boundary. `fixtures/enums.swift` and `test-enums.sh` cover
Swift execution, Dafny proofs, and rejection cases. The Talk Timer example is
a reconstruction of the reported LS-002 shape, not the full application.

Both `indirect enum` and `indirect case` are supported, as are recursive arrays
and mutual record/enum recursion across module files. Swift checks storage
legality; LemmaSwift translates supported fields using compiler identities;
Dafny checks datatype validity and function termination. No extra local
inhabitation checker or trusted axiom is introduced. A recursive type without
a finite base case fails `check` via Dafny's no-instances warning (warnings are
failures), while `gen` can still emit the unverified program.
`fixtures/recursive-nominals.swift` demonstrates the supported operations;
see [recursive value types](../Docs/SUBSET.md#recursive-value-types) for limits.

## Migration status

The current acceptance boundary is documented in
[SUBSET.md](../Docs/SUBSET.md). The connected frontend supports selected
functions, unconstrained generic parameters, Int/Bool/String/arrays, the optional,
stored struct and enum subsets above, arithmetic including
division/remainder, conditional expressions, local mutation, Boolean/optional guards,
while loops, and the supported specification dialect. Generic constraints and
reference-type semantics remain unsupported.

The six inline array operations above are supported; this does not
establish general closure types or the rest of Swift's higher-order collection APIs.

Swift `String` is connected through the real frontend under the currently
admitted `asciiNoCR` profile. Strings can cross function boundaries and appear
in stored-record fields, enum payloads, and arrays. Compiler-bound `==`/`!=`
and `[String].contains` use the profile's explicit equality model; literals are
decoded by SwiftSyntax and checked against the profile. `Character`, other
String operations, and the other configured text profiles remain frontend
work. Set/dictionary backend support is likewise not yet connected to Swift
source forms.

Configured workspaces collect complete modules and preserve authored proof
additions. Old generated proof layouts may require an explicit port; a merge
conflict does not authorize discarding additions or weakening contracts.
Passing the focused fixture suite is not evidence that all historical examples
and case studies pass. Their full migration remains unfinished.

### Compilation context

Tell LemmaSwift what to verify and what Swift needs to compile it:

- `sources`: files containing the `//@ verify` functions you want to verify.
- `compilationSources`: all Swift files needed to compile those files, including support code.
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

The exercised environment is Apple Swift 6.3.2 on 64-bit macOS and Dafny 4.11.0.
SwiftSyntax is pinned to 603.0.2. Select the matching Xcode toolchain with
`xcode-select`; SourceKit and the compiler must come from that installation.
Linux linking support exists but has not been validated.

```sh
./tools/check.sh
swift run --package-path tools lemmaswift extract tools/fixtures/contracts.swift
swift run --package-path tools lemmaswift gen tools/fixtures/contracts.swift
swift run --package-path tools lemmaswift check tools/fixtures/contracts.swift
swift run --package-path tools lemmaswift bindings tools/fixtures/bindings.swift
swift run --package-path tools lemmaswift check --config examples/lemmaswift.toml
```

`extract` and `bindings` report syntax/compiler evidence, not proof results.
`gen` translates; `check` also verifies. For unconfigured source files,
`--output new-file.dfy` refuses an existing file and publishes checked output
only after proof succeeds. Paths belonging to a configured module select that
module. `regen`, `freshness`, and `proof-paths` operate on configured workspaces.

`check.sh` builds and runs compiler-binding, verification, backend-naming, annotation, workspace,
nominal-catalog, struct/enum/optional/closure-integration, text-model, and paired LemmaScript tests.
Workspace filesystem tests use a stub renderer. Configured-proof and compiler-context
tests exercise the real complete-module renderer and Dafny, including nested paths,
proof preservation, imports, bridging headers, source selection, and freshness.
Struct/enum-integration tests also use real Dafny. The shell tools require Bash and jq;
proofs require Dafny; the default paired reference also requires Node and npm.

The root `example/Proofs` workspace uses the flat generator. Its selected proof is
`WordRules.attemptNumber`; the existing contracts and all 19 compilation sources
are unchanged. On the recorded toolchain, run
`scripts/lemmaswift-check.sh lemmaswift.toml` to check freshness
before verification and reject proof-tree drift. The configuration base is
recorded as `.` so a different checkout path alone does not make this workspace
stale; external compiler, SDK, and dependency identities remain tracked.

CI runs the focused suite and builds the Swift examples and Wordle app. The
`examples/Proofs` migration and combined configured-proof/audit CI gates remain
unfinished. Passing the root workspace does not establish their coverage.

The paired reference is **LemmaScript 0.6.1**, installed in an isolated temporary
project with lifecycle scripts disabled. No global installation is changed.
`LSC=/absolute/path/to/lsc` overrides the reference;
`LEMMASWIFT=/absolute/path/to/lemmaswift` selects an existing executable.

Paired tests compare proof outcomes for small-range integer-valued JavaScript
numbers and dense arrays. They do not establish equivalence for floating point,
sparse arrays, Unicode strings, or all generic programs.
