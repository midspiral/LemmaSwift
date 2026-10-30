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

The integer model is part of that claim:

| Model | Meaning |
| --- | --- |
| `swiftChecked` | Supported executable integer operations must stay within signed 64-bit bounds. Modeled traps, including invalid indices and absent optional payloads, must be unreachable. |
| `mathematical` | Executable integers are unbounded. Modeled non-overflow safety obligations still apply, but the proof does not establish Swift overflow safety. Correspondence to Swift execution is conditional on avoiding overflow. |

Unconfigured single-file `gen` and `check` use `swiftChecked`. A configured
module without an `integerModel` entry uses `mathematical`; it can explicitly
select either model in `lemmaswift.toml`. Specification arithmetic is
mathematical in both models. `gen` emits a translation without proving it.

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
such as `\result`, implication, quantifiers, and `.length` into Swift expressions.
`resolve.swift` inserts temporary helpers into copies of the source.
SourceKit supplies their types and bindings; `ProofContext` connects those
bindings back to source parameters, locals, and results.

LemmaSwift then checks that the compiler-selected behavior has a supported
model. `ExpressionTranslator` and the statement translator build the types,
expressions, statements, and declarations in [ir.swift](../tools/src/ir.swift).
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
| `[T]` / `Array<T>` | `SwiftArray<T>` in checked mode; `seq<T>` in mathematical mode |
| `T?` | `Option<T> = None \| Some(value: T)` |
| Supported stored struct | Value datatype with one constructor and one field per stored property |
| Supported enum | Value datatype with one constructor per case and fields for that case's payload |
| Unconstrained function type parameter | Dafny type parameter, without assumed equality or arithmetic |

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
or an admitted direct-field-assignment initializer. Enum construction and switch
patterns use compiler-selected case identities. An exhaustive enum switch
becomes a constructor match: payload bindings exist only in their case.
Recursive records/enums describe finite values, not reference identity or
cyclic heaps. Swift checks legal storage; Dafny checks the inductive datatypes
and proofs.

Optional bindings, `??`, and supported chaining use a shared optional-match
shape: evaluate the input once, then execute its present or absent branch.
Nested optionals preserve the distinction between `nil` and `.some(nil)`.
Explicit `!` and compiler-authorized implicit unwraps require proof that the
payload exists; they do not add a non-nil assumption.

Datatype representation does not grant structural equality to Swift records
or enums. Their equality remains outside the source subset. See
[types](SUBSET.md#types) and [optional values](SUBSET.md#optional-values) for
the exact construction, pattern, mutation, and call boundaries.

## Strings

The source-to-proof path admits `String` only with `textProfile = "asciiNoCR"`,
the default text profile. It maps to `SwiftText`: ASCII scalars excluding
carriage return, with UTF-8 length at most `9223372036854775807`.
These restrictions travel with strings in parameters, results, and compound
values; they are proof premises, not runtime validation.

Ordinary non-interpolated literals are checked against that domain.
Compiler-bound `==`, `!=`, and `[String].contains(value)` use the model's
explicit scalar equality. Other text profiles, `Character`, interpolation,
and general String APIs are not part of this source subset.

## Contracts, purity, termination, and trust

`requires` gives a function's premises; `ensures` specifies its result.
`assert` creates a proof obligation. `assume` emits `assume {:axiom}` and
introduces an unchecked premise: a successful proof remains conditional on it.
`contract` is descriptive annotation text, not a proof obligation.

Ordinary selected functions emit Dafny methods. Selected `//@ pure` functions
emit logical functions with `by method` implementations. The generator derives
the logical body when it can; otherwise it leaves a companion logical-body slot
for an authored definition. Dafny must check the relationship to the executable
body. Pure postconditions are emitted as companion lemmas, not trusted facts.
Specification calls must target selected pure free functions.

`//@ invariant` supplies loop invariants. `//@ decreases` supplies integer
termination measures for supported functions and loops; Dafny may infer
termination when no measure is given. Recursive datatype support does not
prove recursive function termination. A loop condition requiring method-call
lowering needs an explicit decreases measure.

`//@ type` can refine a supported `Int` binding or result to `int` or `nat`;
it does not change Swift's type system. Preconditions, refinements, and
assumptions are not inserted as executable Swift checks. The current call
translation does not support `//@ extern` trusted calls.
See [contracts and trust](SUBSET.md#contracts-and-trust) for proof syntax.

## Configured output and proof preservation

A configured module emits source-owned `.dfy.gen` baselines and `.dfy` proof
files under its `proofRoot`, plus `__LemmaSwiftSupport.dfy` and its baseline,
a `dfyconfig.toml`, and a workspace `proof-manifest.json`.
The Dafny project names the support and authored proof files; they share one
declaration scope. The manifest records configuration, sources, compilation
context, dependency hashes, and generated/proof artifact hashes.

Authored proof additions belong in `.dfy`, never `.dfy.gen`.
The workspace merges additions onto fresh generated code, rejecting replacement
or deletion of baseline lines and ambiguous insertion anchors. Preserve both
files; deleting them to regenerate would discard authored proofs.

Ordinary configured `check` verifies the freshly rendered, merged artifacts in
a staging directory before committing planned writes. `regen` and
`check --emit-only` update artifacts without claiming Dafny verification.
`freshness` renders again and compares recorded artifacts; it is not a proof
run. Direct-file output is separate and refuses to overwrite an existing file.
See the [tools guide](../tools/README.md) for commands.
