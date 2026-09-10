# Flat LemmaSwift tools

These tools translate a supported Swift function and its contracts into Dafny,
then run Dafny to prove the contracts and execution-safety obligations. This is
an end-to-end implementation of the subset below, not feature parity with the
previous `toolchain/` implementation or with every LemmaScript feature.

The structure follows [LemmaScript's tools](https://github.com/midspiral/LemmaScript/tree/main/tools):
one executable, flat implementation files, flat fixture inputs, and explicit
shell entry points. Each implementation file has at most 200 lines.

```text
tools/
  Package.swift
  Package.resolved
  check.sh
  test-fixtures.sh
  test-verification.sh
  test-pairs.sh
  src/                  all Swift implementation files, directly in this folder
  fixtures/             individual Swift/TypeScript fixtures and the LS manifest
  sourcekit/            C module map and header for the official SourceKit API
```

`sourcekit/` is only a SwiftPM interoperability boundary. It contains no parser,
resolver, or alternative semantic model. There are no nested implementation
modules or generated directory trees.

## Translation and ownership

```text
Swift source + //@ contracts
  -> SwiftParser / SwiftSyntax / SwiftOperators
  -> selected declarations and parsed contract expressions
  -> swiftc typecheck + SourceKit identities/types
  -> supported verification IR
  -> checked Dafny operations and contracts
  -> dafny verify
```

| Responsibility | Owner | Flat implementation |
| --- | --- | --- |
| Swift lexing, grammar, and syntax diagnostics | Official SwiftParser / SwiftParserDiagnostics | extract.swift, spec.swift |
| Syntax traversal and operator precedence | Official SwiftSyntax / SwiftOperators | extract.swift, spec.swift |
| Source acceptance, overloads, local bindings, and inferred types | Swift compiler and official sourcekitd API | compiler.swift, compiler-session.swift, sourcekit*.swift |
| Selecting declarations and binding specifications | LemmaSwift glue using those compiler APIs | pipeline.swift, contracts.swift |
| Swift-type-to-verification-type mapping and subset rejection | LemmaSwift | types.swift, expressions.swift, statements.swift, ir.swift |
| Swift execution semantics translated to Dafny | LemmaSwift | transform.swift, dafny-expressions.swift, dafny-emit.swift |
| Proving generated obligations | Dafny | dafny-commands.swift |

This corresponds to LemmaScript's extract -> resolve -> narrow -> transform ->
peephole -> emit pipeline by responsibility. There are no empty narrow or
peephole stages: optional/union narrowing and optimizations are not needed by
this subset. Swift remains responsible for deciding what Swift source means.

Compiler USRs identify declarations and references, including shadowed locals;
there is no second symbol identity or fallback name search. The translation
stores supported types by compiler identity because Dafny still needs types.
SourceKit does not expose a complete typed AST. Missing or conflicting required
facts cause an error instead of guessed inference. The compiler and loaded
SourceKit library come from the same Swift installation, and requests validate
that their source snapshot has not changed.

## Contracts

Place directives on their own lines immediately before a free function:

```swift
//@ verify
//@ requires value >= 0
//@ requires value <= 100
//@ ensures \result == value + 1
func increment(_ value: Int) -> Int {
  return value + 1
}
```

`verify` explicitly selects each function; calls must target another selected
function in the same file. `pure` is accepted as an optional marker, but cannot
permit extra effects. Unknown directives, duplicate markers, nested annotations,
and orphan directives are errors. LemmaScript places its verify/contracts inside the function body;
the paired fixtures intentionally preserve each tool's annotation convention.

Contracts use ordinary supported Swift expressions. SwiftParser tokenization
recognizes the sole additional spelling, `\result`, which becomes the reserved
`result` reference. Source parameters and local variables cannot use that name.
LemmaSwift appends temporary helper functions containing the expressions,
runs the Swift compiler on the combined source, and uses SourceKit to resolve
the helper parameters and every contract reference. It maps their identities
back to the verified function's parameters and result. There is no separate
handwritten specification expression parser or name resolver.

Contract arithmetic is mathematical integer arithmetic. Executable Swift
arithmetic is checked separately against the signed 64-bit Int domain; the
proof must show that every executed addition, subtraction, multiplication, and
unary negation avoids overflow. Contracts describe proof conditions, not runtime
checks inserted into the Swift program. Callers must meet preconditions.

## Implemented and missing

| Area | Implemented | Still unsupported |
| --- | --- | --- |
| Declarations | Standalone selected free functions; unconstrained generics; compiler-selected call targets | Protocol constraints, where, generic nominal types/methods, extensions, classes, actors, macros, conditional compilation |
| Types | 64-bit Int, Bool, generic parameters, arrays of supported elements | String, floating point, other integer widths, tuples, optionals, dictionaries, sets, reference types |
| Expressions | Decimal literals, locals/parameters, arithmetic, comparisons, Boolean short circuit, array literals/count/indexing | Division, remainder, wrapping arithmetic, casts, closures, arbitrary members or built-ins |
| Statements | Initialized let/var, assignment, if/else, return, selected function calls | Loops/invariants, switch, async/throws, inout, ownership modifiers, destructuring |
| Array mutation | Local value copies, indexed replacement, discarded-result remove(at:) | General collection algorithms, nested property mutation, arbitrary mutating methods |
| Contracts | requires, ensures, result; compiler-checked Bool expressions | Function calls inside contracts, quantifiers, ghost code, assumptions, proof-file merging |

Unconstrained generic values can be passed, stored, and selected. They cannot be
compared for equality without a separately supported constraint model. Arrays
are Dafny sequences with an Int-sized count. Swift's local array copy/update
becomes sequence assignment/update; removal becomes concatenated slices. Every
executed index operation produces a bounds obligation. Boolean AND and OR retain
short-circuit evaluation, including the reachability of trapping operations.

The `setAt<T>` and `removeAt<T>` fixtures prove index safety, result length,
and composition through concrete callers. Their current contracts do not prove
element-by-element preservation; that requires a richer specification model.

The accepted input is one standalone library source file, with optional plain
`import Swift`. Package dependency resolution, multiple source files, custom
compiler flags, and target selection have not been added. General out-of-memory
behavior and reference-element semantics are outside this value-level model.

## Build, run, and verify

The exercised environment is Apple Swift 6.3.2 on 64-bit macOS and Dafny 4.11.0.
The package requires macOS 14 or later, and translation requires a 64-bit host.
SwiftSyntax is pinned to 603.0.2. Select a matching Xcode toolchain with
`xcode-select`; the macOS SDK is supplied to Swift and SourceKit. The package
also contains Linux linking support, but that platform has not been validated.
The shell tools require Bash and jq; proof checks require dafny on PATH.
The default paired reference installation also requires Node.js and npm.

```sh
./tools/check.sh
swift run --package-path tools lemmaswift extract tools/fixtures/contracts.swift
swift run --package-path tools lemmaswift gen tools/fixtures/contracts.swift
swift run --package-path tools lemmaswift check tools/fixtures/contracts.swift
swift run --package-path tools lemmaswift bindings tools/fixtures/bindings.swift
./tools/test-pairs.sh
```

extract shows selected syntax/contracts as JSON; it is not a proof result.
bindings reports compiler evidence, including overloads and local type facts.
gen translates to Dafny without proving it. check translates and runs Dafny;
both translation errors and proof failures exit unsuccessfully. gen and check
accept `--output new-file.dfy`. Existing output files are rejected to preserve
proof additions. check writes requested output only after successful verification.
Without --output, verification artifacts live in a temporary directory and are
removed after the run.

check.sh builds the executable, enforces the source-file limit, and runs all
three test scripts. test-fixtures.sh checks compiler evidence and CLI behavior;
test-verification.sh checks Swift translation, successful proofs, and rejected
unsupported or unsafe programs. The paired gate test-pairs.sh verifies
corresponding Swift and TypeScript magnitude, generic
head/length, and bounded increment functions. It also changes increment's body
while keeping its postcondition and requires both verifiers to reject it.
The TypeScript project uses LemmaScript-files.txt and runs lsc check with no
file argument. Generated proof artifacts stay in disposable test projects.

The default reference is the published **LemmaScript 0.6.1** package, installed
locally into the test's temporary directory with lifecycle scripts disabled.
No global package is installed or patched. `LSC=/absolute/path/to/lsc` explicitly
overrides the reference; `LEMMASWIFT=/absolute/path/to/lemmaswift` selects an
already-built Swift executable. The script reports which reference it used.

Paired tests compare proof outcomes within a common domain: integer-valued
JavaScript numbers in the stated small ranges and dense arrays. They do not
establish equivalence for JavaScript floating point, sparse arrays, strings,
or every generic program; neither do they require identical generated Dafny.

Root documentation, scripts, CI, and examples may still refer to the former
toolchain/ project. Their full migration and the previous verifier's broader
feature set are separate work from this flat implementation.
