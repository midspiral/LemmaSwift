# Semantic translation

LemmaSwift translates selected Swift functions into Dafny and checks their
contracts and generated safety obligations. This page explains that translation
in the current [tools implementation](../tools/src/).
The [verified subset](SUBSET.md) defines the admitted source forms; the
[codebase map](CODEBASE_MAP.md) identifies their implementation files.

## The proof claim

A successful `check` establishes the emitted obligations for admitted inputs
satisfying the function's preconditions and type/profile restrictions, under
any explicit assumptions. It does not verify unselected application code or
insert runtime validation into Swift.

For workspaces with hand-written Dafny additions, the claim also assumes
that the additions preserve the generated program and its trusted contracts.
This requires review of the merged proof files ([SI-35](ISSUES.md#si-35-proofadditions-structural-gate-bypasses-deferred-design-pass)).

The integer model is part of that claim:

| Model | Meaning |
| --- | --- |
| `swiftChecked` | Supported executable integer operations must stay within signed 64-bit bounds. Modeled traps, including invalid indices and absent optional payloads, must be unreachable. |
| `mathematical` | Executable integers are unbounded. Modeled non-overflow safety obligations still apply, but the proof does not establish Swift overflow safety. Correspondence to Swift execution is conditional on avoiding overflow. |

Both unconfigured single-file `gen`/`check` and configured modules default to
`swiftChecked`; a module can explicitly opt into unbounded executable integers
with `integerModel = "mathematical"` in `lemmaswift.toml`. Specification
arithmetic is mathematical in both models. `gen` emits a translation without
proving it.

## Compiler facts and verification IR

The pipeline is:

`Swift source → Swift parsing and compiler facts → verification IR → Dafny`

SwiftParser, SwiftSyntax, and SwiftOperators provide syntax and operator
structure. The matching Swift compiler and SourceKit provide typechecking,
inferred types, overload selection, and declaration identities (USRs).
LemmaSwift does not substitute name matching for missing compiler evidence.

`translateSource` or `translateModule` first typechecks the original Swift.
For a configured module, compilation sources can include files without selected
functions: they still supply compiler context and nominal declarations.
`//@ verify` selects functions for translation; calls must resolve to supported
targets, including selected free functions.

Specifications need compiler facts too. `spec.swift` rewrites proof notation
such as `\result`, `\old`, `\index`, `perm(a, b)`, implication, quantifiers, and `.length`
into Swift expressions. `resolve-specs.swift` inserts temporary helpers into copies of the source.
SourceKit supplies their types and bindings; `ProofContext` connects those
bindings back to source parameters, locals, and results.

LemmaSwift then checks that the compiler-selected behavior has a supported
model. `ExpressionTranslator` and the statement translator build the types,
expressions, statements, and declarations in [ir.swift](../tools/src/Core/ir.swift).
`transform.swift` lowers executable behavior and safety checks;
`dafny.swift` renders logical expressions, declarations, and support definitions.
Missing compiler facts or unsupported behavior cause translation errors.
Successful Swift typechecking alone does not establish a valid Dafny model.

## A small example

This function is from [short-circuit.swift](../tools/fixtures/short-circuit.swift),
which is exercised by [test-verification.sh](../tools/test-verification.sh):

```swift
//@ verify
//@ requires value < 9223372036854775807
//@ ensures \result == value + 1
func safeIncrement(_ value: Int) -> Int {
  return value + 1
}
```

Its checked-mode translation has the following shape. This is schematic:
support declarations, redundant validity clauses, and generated temporaries
are omitted.

```dafny
method safeIncrement(value: SwiftInt) returns (res: SwiftInt)
  requires value < 9223372036854775807
  ensures res == value + 1
{
  var next: int := value + 1;
  assert -9223372036854775808 <= next <= 9223372036854775807;
  res := next;
  return;
}
```

`SwiftInt` is an integer subset type with those 64-bit bounds. The addition in
the postcondition is mathematical; the executable addition has a separate
range obligation. The precondition makes that obligation provable. In
`mathematical` mode, `Int` maps to Dafny `int` and that overflow check is absent.

## Values and executable behavior

| Swift value | Dafny representation |
| --- | --- |
| `Bool` | `bool` |
| `Int` | `SwiftInt` in checked mode; `int` in mathematical mode |
| `UInt8` & fixed-width integers (`UInt16`, `UInt32`, `UInt64`, `Int32`, `Int64`, `UInt`) | Checked subset types (`SwiftUInt8`, `SwiftUInt16`, …) with exact bit-width bounds, checked arithmetic, pure-arithmetic bitwise/shift helpers (including unary `~`), `T(_:)`/`T(exactly:)`/`T(bitPattern:)`/`T(truncatingIfNeeded:)`, `.bigEndian`, `isMultiple(of:)`, overflow-reporting ops, and zero-axiom `T.random(in:)` |
| `Foundation.Data` | `SwiftData(bytes: seq<SwiftUInt8>, startIndex: int)` preserving Foundation slice `startIndex` soundness |
| `Foundation.UUID` | Built-in on-demand `type SwiftUUID(==, !new)` (zero audit findings) |
| `//@ extern opaque(...)` | Audited `type {:axiom} Name(!new)` or `type {:axiom} Name(==, !new)` with `swiftc` conformance probes |
| `Range<T>` / `ClosedRange<T>` | `SwiftRange<T>` / `SwiftClosedRange<T>` with bounds validity |
| `String` & `Character` | `SwiftText` (`asciiNoCR` ASCII sequence + `SwiftCharacter`/`SwiftTextIndex`, or `opaque` canonical NFC scalar sequence) |
| `[T]` / `Array<T>` & `ArraySlice<T>` | `SwiftArray<T>` in checked mode (`seq<T>` in mathematical mode); fail-closed `ArraySlice` |
| `Set<T>` | `SwiftSet<T>` in checked mode (`set<T>` in mathematical mode) for modeled `Hashable` element types |
| `Dictionary<K, V>` | `SwiftMap<K, V>` in checked mode (`map<K, V>` in mathematical mode) for modeled `Hashable` keys and modeled values |
| Tuples `(A, B, ...)` | Dafny tuples with positional (`.0`, `.1`) and labeled projection |
| `T?` | `Option<+T> = None \| Some(value: T)` |
| `Result<T, E>` | `SwiftResult<+T, +E> = Ok(value: T) \| Err(error: E)` |
| `any Error` / `Error` | On-demand zero-axiom `datatype SwiftAnyError = AnyError` (non-`Equatable`, non-`Hashable`) |
| Supported stored `struct` (non-generic or generic) | Value datatype with one constructor and one field per stored property |
| Supported `enum` (non-generic or generic) | Value datatype with one constructor per case and fields for that case's payload |
| Type parameter `T` | Dafny `T` (unconstrained) or `T(==)` (`T: Equatable` / `T: Hashable`) |

Checked arrays constrain length and preserve the element model recursively.
Local array append, element replacement, and removal become sequence
reassignments. Indexing, replacement, and removal require valid indices;
checked append also requires room for the increased length.

Arithmetic `/` and `%` use truncation toward zero and a remainder with the
dividend's sign, rather than Dafny's Euclidean operations. Executable operations
require a nonzero divisor. Checked division and remainder also exclude the
signed-minimum / `-1` overflow case.

Lowering preserves supported evaluation order, short-circuit Boolean operators,
and conditional branches. Safety checks apply on the paths where expressions
execute. Record-constructor arguments are evaluated in source order before
being placed in datatype-field order.

Record construction uses the compiler-selected synthesized memberwise initializer
or a verified local initializer (`init` / `init?` / `init!`, including stored-property
defaults, guards, branching initialization, and `self.init` delegation). Enum construction
and switch patterns use compiler-selected case identities. An exhaustive enum switch
becomes a constructor match: payload bindings exist only in their case.
Recursive records/enums describe finite values, not reference identity or
cyclic heaps. Swift checks legal storage; Dafny checks the inductive datatypes
and proofs.

Optional bindings, `??`, and supported chaining use a shared optional-match
shape: evaluate the input once, then execute its present or absent branch.
Nested optionals preserve the distinction between `nil` and `.some(nil)`.
Explicit `!` and compiler-authorized implicit unwraps require proof that the
payload exists; they do not add a non-nil assumption.

Swift 6 typed throwing declarations (`throws(E)`, including `//@ pure` throwing
functions and throwing computed properties) lower to `SwiftResult<T, E>`
values (`Ok(v)` on normal return, `Err(e)` on `throw`), and untyped `throws`
lowers to `SwiftResult<T, SwiftAnyError>` using an on-demand zero-axiom
`datatype SwiftAnyError = AnyError` (including `mutating throws`, which returns
`(self, res)` preserving `self` updates on both `Ok` and `Err`). `try`
propagates `Err` (including typed→untyped widening), `try?` converts `Ok(v)` /
`Err(_)` to `Some(v)` / `None`, and `do`/`catch` matches error values (catch-all,
`catch let e`, implicit `error`, and enum case patterns on typed `do` with
automatic rethrow; downcast/pattern catches on untyped `do` are rejected
fail-closed). `rethrows`, `try!`, and throwing initializers are rejected.

Synthesized `Equatable` (`==` / `!=`) and `Hashable` conformances on structs and
enums are admitted after checking via whole-module `swiftc -emit-silgen` witness-table
inspection that every stored field/payload uses a modeled structural equality and
no custom `static func ==` or `hash(into:)` overrides it; custom equality remains
rejected. Local field/path updates (`record.field = v`,
`arr[i].field = v`) and `mutating` methods lower to pure value updates and
return the updated receiver. See [types](SUBSET.md#types) and
[expressions and statements](SUBSET.md#expressions-and-statements) for the exact
construction, pattern, mutation, and call boundaries.

## Strings

Two text profiles are supported in `lemmaswift.toml`:

- `textProfile = "asciiNoCR"` (default): maps `String` to `SwiftText`—ASCII
  scalars excluding carriage return, with UTF-8 length at most
  `9223372036854775807`. Admits ordinary non-interpolated ASCII literals, `==`,
  `!=`, `<`/`<=`/`>`/`>=`, `.count`, `.isEmpty`, `+`, `.hasPrefix`, `.starts(with:)`,
  `.hasSuffix`, `.uppercased()`, `.lowercased()`, `.first`, `.last`, `.prefix(_:)`,
  `.dropFirst(_:)`, `.dropLast(_:)`, `Character`, function-local `String.Index`,
  `Array(string)`, `String.append`, ASCII integer/radix parsing, pure closures,
  and collection membership. The ASCII/no-CR domain travels as a proof premise,
  not runtime validation.
- `textProfile = "opaque"` (see [DESIGN_SWIFT_STRINGS.md](DESIGN_SWIFT_STRINGS.md#3-the-opaque-text-profile-canonical-unicode-strings)): models
  arbitrary valid Swift Unicode `String` values by their canonical NFC scalar
  sequence with zero caller premise and zero axioms. Admits any non-interpolated
  Unicode literal (NFC-normalized at translation time), `==`, `!=`, `.isEmpty`,
  `Set<String>`, `Dictionary<String, V>`, and `[String].contains`. Operations
  that depend on grapheme/UTF-8 structure (`.count`, `+`, `.hasPrefix`,
  `.hasSuffix`) are rejected fail-closed.

Other text profiles (`utf8Bytes`, `unicodeNFC`, `grapheme`) and string
interpolation are not part of this source subset (`Character` and `String.Index`
are supported under `asciiNoCR` and rejected under `opaque`).

## Contracts, purity, termination, and trust

`requires` gives a function's premises; `ensures` specifies its result.
`assert` creates a proof obligation. `assume` emits `assume {:axiom}` and
introduces an unchecked premise: a successful proof remains conditional on it.
`ghost let` / `ghost` introduce proof-only Dafny ghost variables erased at Swift
runtime. `contract` is descriptive annotation text, not a proof obligation.

Ordinary selected declarations emit Dafny methods. Selected `//@ pure`
declarations emit logical functions with `by method` implementations. The
generator derives the logical body when it can; otherwise it leaves a companion
logical-body slot for an authored definition. Dafny must check the relationship
to the executable body. Pure postconditions are emitted as companion
`<name>_ensures` lemmas so proofs requiring induction or case splits can live in
`.dfy` (unless paired with `//@ opaque`, which emits `function {:opaque}` with
`ensures` directly on the function and `reveal <name>();` inside `by method`).
Specification calls may target selected `//@ pure` free functions,
value-type methods, verified computed properties, and pure inline collection
combinators.

`//@ invariant` supplies loop invariants for `while` and `for` loops.
`//@ decreases` supplies integer termination measures for recursive functions
and `while` loops (required on `while` loops because they lower to `while true { ... break }`;
rejected on `for` loops because the loop range supplies termination). Recursive
datatype support does not prove recursive function termination.

`//@ type` can refine a supported `Int` binding or result to `int` or `nat`;
it does not change Swift's type system. Preconditions, refinements, and
assumptions are not inserted as executable Swift checks. `//@ extern` emits a
trusted `function {:axiom}` or `method {:axiom}` signature without translating
its body, and `//@ assume_final` emits a `lemma {:axiom} <name>_assume_final()`
marker on stateless non-`final` class methods, making trusted boundaries explicit
to `dafny audit`.
See [contracts, ghost state, and workspaces](SUBSET.md#contracts-ghost-state-and-workspaces)
for proof syntax.

## Configured output and proof preservation

A configured module emits source-owned `.dfy.gen` baselines and `.dfy` proof
files under its `proofRoot`, plus `__LemmaSwiftSupport.dfy` and its baseline,
a `dfyconfig.toml`, and a workspace `proof-manifest.json` (and may configure
`proofFiles` for standalone authored proofs and `stubModules` for isolated
unreached imports).
The Dafny project names the support, standalone proof, and authored proof files;
they share one declaration scope. The manifest records configuration, sources,
compilation context, dependency hashes, and generated/proof artifact hashes.

Authored proof additions belong in `.dfy`, never `.dfy.gen`.
The workspace merges additions onto fresh generated code, running structural
`ProofAdditions` checks (subject to [SI-35](ISSUES.md#si-35-proofadditions-structural-gate-bypasses-deferred-design-pass))
and rejecting replacement or deletion of baseline lines and ambiguous insertion
anchors. Preserve both files; deleting them to regenerate would discard authored proofs.

Ordinary configured `check` runs both `dafny verify` and `dafny audit` (reconciling
every audit finding line-by-line against authorized Swift trust escapes) on the
freshly rendered, merged artifacts in a staging directory before committing
planned writes. `regen` and `check --emit-only` update artifacts without claiming
Dafny verification.
`freshness` renders again and compares recorded artifacts; it is not a proof
run. Direct-file output is separate and refuses to overwrite an existing file.
See the [tools guide](../tools/README.md) for commands.
