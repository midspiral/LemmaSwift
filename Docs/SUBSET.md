# The verified subset

This page describes the current source-to-Dafny path in `tools/`, reviewed on
2026-10-03. It is an implementation status document, not a list of migration
targets. A feature is not supported merely because the annotation reader,
nominal catalog, verification IR, or Dafny backend recognizes it.

`gen` produces Dafny code for supported Swift. `check` also runs Dafny to verify
the contracts and generated safety obligations under the selected verification
model.

See the [tools guide](../tools/README.md) for commands and the
[codebase map](CODEBASE_MAP.md) for implementation entry points.

## Declarations and calls

- `//@ verify` selects a function for translation. An unselected function's
  contract is not a proof of its implementation.
- Selected free functions may have unconstrained generic parameters. Their
  parameters, result, contracts, and body must use supported types and operations.
- Calls to selected free functions use the compiler-selected declaration,
  including overload and shadowing decisions. Generic-to-generic and
  concrete-to-generic calls are covered by
  [generic-forwarding.swift](../tools/fixtures/generic-forwarding.swift).
- A configured module can supply selected functions and type declarations from
  multiple files. This is not arbitrary imported-library verification.
- Calls inside specifications must target selected `//@ pure` functions.

Function effects (`async`, `throws`), generic constraints and `where` clauses,
parameter packs, `inout`, ownership modifiers, variadic parameters, and default
parameter values are outside the selected-function subset. Class-, actor-,
protocol-, and nested-function owners are rejected.

There is no general receiver or member-dispatch model: calls such as
`value.method()` or `Type.method()`, implicit-`self` access, and computed-property
verification are not supported call paths. Discovering a member declaration, or
translating a receiver-independent member body on its own, does not establish
support for calling it as a Swift method.

## Types

| Current source type | Verification representation and limits |
| --- | --- |
| `Bool` | Dafny `bool`. |
| `Int` | Integer representation selected by the integer model below; the exercised Swift target is 64-bit. |
| `String` | `SwiftText` under `textProfile = "asciiNoCR"`: ASCII without carriage return and with a bounded UTF-8 length. Compiler-bound `==`, `!=`, and `[String].contains` use the same explicit scalar equality. |
| Unconstrained function type parameter `T` | Dafny type parameter. Values can be passed, stored, and returned; equality and arithmetic on `T` are not supported. |
| `[T]` / `Array<T>` | Dafny sequence of a supported element type, including nested arrays. |
| `T?` / `Swift.Optional<T>` | `Option<T> = None \| Some(value: T)` for a supported wrapped type, including nested optionals. |
| Local, non-generic stored struct | Named Dafny value datatype, subject to the checks below. |
| Local, non-generic enum | Dafny datatype with one constructor per case and one field per associated value; see limits below. |

The source type mapper does **not** currently connect `Character`, `UInt8` or
other integer widths, floating point, tuples, first-class function/closure values,
`Set`, `Dictionary`, classes, actors, or generic nominal types.
Some have backend implementations or historical designs; they are not current
source-to-proof support.

### Basic stored structs

A struct used by a selected function can contain stored `Int`, `Bool`, `String`, other
supported structs/enums, and arrays/optionals of these types. Nested type declarations and
type-only files in a configured module are supported. Recursion through arrays
or supported enums is allowed; Swift checks storage legality. See
[Recursive value types](#recursive-value-types) below.

The supported operations are:

- Use a record as a parameter, result, or local value.
- Read a compiler-bound stored field in a body or contract.
- Construct a value using a supported initializer, including contextual
  `.init(...)`.
- Copy or replace an entire local record, or replace a local array element.
  These are value updates; they do not update another copy.

For example:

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

The Swift compiler determines that `lap` has type `LapRecord`.
`NominalCatalog` stores the declaration and its members under compiler IDs.
`NominalModels` checks the stored fields and builds the datatype description
used by the Dafny generator. It builds models when a type is used, including
types needed by its fields; it does not infer Swift types.

Construction checks the initializer selected by the compiler. It accepts the
synthesized memberwise initializer or a local authored initializer consisting
only of direct `self.field = parameter` assignments, with every stored field
and parameter used exactly once and matching types. Arguments are evaluated
in source order before being arranged in the datatype's field order.

Construction with stored defaults, omitted/defaulted parameters, extra
computation, side effects, or initializer delegation is rejected. Accepting
the direct-assignment form is not general verification of initializer bodies.

Computed-property reads, property observers/wrappers, lazy storage, and
reference-valued fields are unsupported. Writing `record.field = value`,
nested property-path updates, and mutating methods are unsupported.
Record equality is rejected even for synthesized `Equatable`, as is equality
on arrays containing records. A Dafny datatype's structural equality is not
automatically the Swift equality operation.

The catalog also records extensions and unsupported declarations so that later
checks can account for them. It does not make their behavior available for
verification. Conditional extensions are rejected for modeled records.
Attribute syntax and other unmodeled declaration features can block record
modeling across the module, not only on the selected record.

### Enum sums and associated-value products

A supported enum is a choice between cases (a **sum**). Each case carries all
of its associated values together (a **product**). For example:

```swift
enum TimerAction { case setTime(Int); case reset }

//@ verify
//@ ensures \result >= 0
func nonnegativeTime(_ action: TimerAction) -> Int {
  switch action {
  case .setTime(let time): return time >= 0 ? time : 0
  case .reset: return 0
  }
}
```

The checked-mode datatype is equivalent to
`datatype TimerAction = setTime(value: SwiftInt) | reset`.
The payload belongs to `setTime`; there is no independent tag or universal
payload. Case construction and switch patterns use the compiler-selected case
USR, not a comparison of case names. Payload types come from exact compiler
type facts at the declaration. Generated payload-field IDs are internal keys
scoped to that case, not invented Swift declaration USRs.

Supported operations and boundaries:

- Construct cases with `Type.case(...)`, contextual `.case(...)`, or a nullary
  `.case`. A computed metatype receiver is rejected; its evaluation cannot be
  discarded. Custom initializers and static factories are not case construction.
- Pass, return, copy, and replace enum values. Payloads may contain `Int`, `Bool`,
  supported records/enums, and arrays, including recursive dependencies.
- Switch on an enum with one case pattern per arm. Bind payloads with `let` or
  `var`, discard individual payloads with `_`, or omit all payloads (`case .foo`).
  Patterns bind compiler-identified locals, preserving shadowing.
- Cover every case or provide a final `default`. The translator expands default
  to the remaining constructors and emits a Dafny `match`. The subject is
  evaluated once; only the selected arm executes. Nested switches are supported.
- Use statement assertions/assumptions inside arms. Pure functions can derive
  logical match expressions and prove them against the executable match body.
  A sole switch can supply an implicit function result. General switch
  expressions inside initializers, arguments, or `return` are not connected.
- Use an exhaustive `switch` as the complete expression of a contract, assertion,
  assumption, or invariant. Its arms can test cases and bind associated values,
  so payload facts stay guarded by the constructor that owns the payload. Each
  arm contains one expression; the statement-switch pattern limits above also
  apply to specification switches.

Raw-value, empty, and generic enums are rejected, as are
defaulted payloads and payload types outside the subset. Enum equality remains
unsupported, including synthesized `Equatable` and arrays containing enums.
`where` clauses, grouped or nested patterns, literal/expression patterns,
`@unknown default`, executable `if case`/`guard case`, `fallthrough`, and switch-targeted
`break` are not supported. A loop inside an arm may still use loop `break`;
`continue` in a switch inside a loop retains its loop target.

[enums.swift](../tools/fixtures/enums.swift) reconstructs the reported Talk Timer
LS-002 `setTime(Int)` / `reset` shape and exercises the larger subset. It is not
the original unavailable repro or verification of the full application's reducer.

### Recursive value types

Both `indirect enum` and `indirect case` are supported. Records and enums can
also refer to themselves through arrays, and mutually recursive declarations
can live in different files of the same configured module. For example:

```swift
indirect enum Peano { case zero; case successor(Peano) }
struct ValueTree { let value: Int; let children: [ValueTree] }
```

These become ordinary inductive Dafny datatypes, conceptually:

```dafny
datatype Peano = zero | successor(previous: Peano)
datatype ValueTree = MakeValueTree(value: SwiftInt, children: SwiftArray<ValueTree>)
```

Responsibilities remain separate:

- **Swift** checks type correctness and legal storage. Direct recursive stored
  structs are not made legal by the translator.
- **LemmaSwift** preserves compiler identities and checks every reachable field
  or payload has a supported model. A recursive type reference may refer to a
  model still being built; no incomplete datatype is emitted. Unsupported
  fields are not skipped merely because a cycle was encountered.
- **Dafny** checks the emitted datatypes and function proofs. There is no local
  finite-construction solver and no inhabitance axiom. In Dafny 4.11.0, a type
  such as `Endless = next(Endless)` produces a no-instances warning; the verifier's
  warnings-as-failures policy makes `check` fail. `gen` still emits it without
  claiming a proof.

`Peano.zero` provides a finite base case; `ValueTree(value: 0, children: [])`
does too. The model is finite **values**, not reference identity or cyclic heaps.
Existing construction, field reads, copying, and enum switches work unchanged.

Datatype recursion does not establish function termination. Dafny can infer
structural descent for a call on a smaller payload; a call with the same value
fails its termination check. Explicit `//@ decreases` expressions currently
require `Int`; broader termination annotations are separate work. Generic nominal types, reference types,
nominal equality, and property-path mutation remain outside this subset.

[recursive-nominals.swift](../tools/fixtures/recursive-nominals.swift) exercises
these positive cases. The verification gate also requires Dafny failures for
an ungrounded datatype, a non-decreasing recursive function, and a false contract.

## Expressions and statements

| Current path | Limits |
| --- | --- |
| Decimal integer and Boolean literals; parameter/local references | Integer separators and the direct signed `Int.min` literal spelling are supported. |
| `+ - * / %`, unary `-`, integer comparisons | Standard-library integer operations; see the integer model below. |
| `&&`, `||`, `!`, `condition ? a : b` | Boolean conditions; short-circuit evaluation is preserved. |
| `==` / `!=` | `Int`, `Bool`, and arrays/optionals whose elements support equality; not records, enums, or unconstrained generic elements. Comparing an optional with `nil` only tests presence and does not require payload equality. |
| Selected free-function calls | Compiler-bound targets, including the generic calls described above. |
| Array literals, `.count`, integer subscripts | Bounds are proof obligations, not assumed valid. |
| `Array.contains(where:)`, `allSatisfy`, `firstIndex(where:)`, `map`, `filter`, `reduce` | Compiler-bound standard-library operations with inline, read-only callbacks; see the subset below. |
| Stored-record construction and field reads | Only the basic struct subset above. |
| Enum construction and `switch` | Statement switches use the enum subset above and optional `.none` / `.some(binding)` cases. Proof expressions can use a complete exhaustive switch for case tests and guarded payload access; no general pattern matching. |
| Initialized single `let` / `var` bindings and local reassignment | Optional `var` declarations can use Swift's default `nil`; other uninitialized locals and tuple destructuring are unsupported. |
| `return` and supported implicit returns | The returned value must match the function's modeled result type. |
| `if`, `else if`, `else`, `guard` | Boolean conditions and named optional `let` / `var` bindings, including shorthand and comma-separated conditions. |
| `nil`, `.none`, `.some(value)`, `??` | Standard Swift.Optional operations; fallback evaluation is lazy. See the optional subset below. |
| `while`, unlabelled loop `break` / `continue` | Supported bodies; invariants/decreases can supply the loop proof. Switch-targeted `break` is rejected. |
| Local-array `append(value)`, `remove(at: index)`, and `array[index] = value` | Plain mutable local arrays; the removal form is a statement, not an expression returning the removed value. |

Array mutation becomes reassignment of an immutable Dafny sequence. Indexing,
replacement, and removal require valid indices. Checked-mode append also
requires that the increased length fit Swift `Int`.

`for` loops, `repeat`, non-enum switches, labelled loop control, `defer`, throwing,
bitwise operations, shifts, and general collection APIs are not connected in the
current statement/expression translators. In particular, annotation attachment
to a `for` loop and backend support for a range loop do not make Swift `for`
verification available.

### Inline array callbacks

`Array.contains(where:)`, `allSatisfy`, `firstIndex(where:)`, `map`, `filter`, and
`reduce` accept an inline closure containing one expression, optionally preceded
by `return`. The closure can use named or typed parameters, shorthand parameters,
and read-only implicit captures of supported value types. Unary callbacks receive
the element as `$0`; `reduce` receives the accumulator as `$0` and the element as
`$1`. Unused named parameters can be written `_`. Calls inside a callback must
target selected `//@ pure` free functions. For example:

```swift
//@ verify
//@ ensures \result <==> exists(i, 0 <= i && i < values.count && values[i] == needle)
func hasValue(_ values: [Int], _ needle: Int) -> Bool {
  values.contains { $0 == needle }
}

//@ verify
//@ ensures \result.count == values.count
//@ ensures forall(i, 0 <= i && i < values.count ==> \result[i] == values[i])
func copyValues(_ values: [Int]) -> [Int] { values.map { $0 } }

//@ verify
//@ ensures \result == 4
func subtractInOrder() -> Int { [1, 2, 3].reduce(10) { $0 - $1 } }
```

The receiver and captured values are evaluated once at the call. `reduce` also
evaluates its initial value once, after its receiver. Elements are visited in
index order:

| Operation | Result | Empty array |
| --- | --- | --- |
| `contains(where:)` | Stops at the first `true` | `false` |
| `allSatisfy` | Stops at the first `false` | `true` |
| `firstIndex(where:)` | Least matching index, or `nil` | `nil` |
| `map` | Callback results in input order, with the same length | `[]` |
| `filter` | Every matching element in input order, preserving repeated elements | `[]` |
| `reduce` | Left fold: each callback receives the previous result and next element | Initial value |

`map` results and `reduce` accumulators can use any already-supported value type,
including generic parameters, optionals, stored records, and enums. Later mutation
of a captured local or receiver does not change a completed operation's result.
Compiler identities preserve named-parameter shadowing.

Callback division, arithmetic overflow in checked mode, indexing, unwrapping,
and pure-callee preconditions remain proof obligations exactly where the callback
executes. `map` and `filter` visit every element. `reduce` checks safety at the
accumulator values produced by earlier invocations, rather than requiring every
possible accumulator to be safe. No callback executes for an empty array.
Callback Boolean short-circuiting is also preserved.
Selected pure helper calls keep their contracts and termination obligations;
the translator does not infer decreasing domains for recursion through callbacks.
Pure collection operations retain the receiver's element type, including literal
arrays. Their callback proof hints are checked by generic lemmas, without adding
restrictions to unconstrained Swift type parameters.

In Dafny, the three short-circuit queries share a recursive `CollectionFind`
function. `map` constructs a sequence of callback results; `filter` recursively
keeps matching elements; `reduce` recursively carries the accumulator forward.
Ghost conditions record the exact source-safety obligations on visited inputs,
alongside the callback's Dafny precondition. Logical and executable calls use
these same definitions and callback bindings.

This is not general higher-order support. Stored or escaping callbacks,
throwing closures, explicit capture lists, captured-variable mutation, multiple
statements, collection operations inside a callback, and `reduce(into:)` remain
outside the subset. Operations can be chained outside callbacks, such as
`values.map { $0 }.filter { $0 > 0 }`. These calls are not accepted directly in specification
expressions; use supported quantifiers or selected pure functions for contracts.
Custom methods with the same spelling are not standard-library operations.

[closures.swift](../tools/fixtures/closures.swift) and
[test-closures.sh](../tools/test-closures.sh) exercise Swift execution, quantified
result contracts, first-index minimality, map/filter order, left-fold results,
pure literal and generic operations, capture snapshots, lazy and eager safety
obligations, compiler-selected overloads, cross-file contexts, and both integer models.

### Optional values

`T?` holds either `nil` or a value of `T`. It supports the primitive types,
generic parameters, records, enums, and arrays listed in this subset, plus
nested optionals.

- **Creation:** `nil`, `.none`, `.some(value)`, `Optional(value)`, and qualified
  forms such as `Optional<Int>.some(1)` and `Optional<Int>.init(1)`.
  Swift's implicit optional wrapping works in
  assignments, returns, call arguments, array elements, and constructor arguments.
  For `Int??`, `nil` and `.some(nil)` remain different values.
- **Binding:** `if let` / `if var` expose the value inside the successful branch;
  `guard let` / `guard var` expose it in the following code. Shorthand bindings
  are supported. Comma-separated conditions run left to right and stop at the
  first failure.
- **Unwrapping:** `value!` extracts the payload. `T!` locals, stored properties,
  and verified function results unwrap when a supported use requires `T`.
  Dafny proves that a value exists at each unwrap; optional uses preserve `nil`.
- **Chaining:** read stored fields, array counts, and array subscripts through
  `?.` / `?[]`. Each receiver is evaluated once; later accesses and indices run
  only on the present path. Optional-valued members retain their optional depth.
- **Loops:** `while let` / `while var`, including shorthand and comma-separated
  conditions, check and bind on every iteration. Bindings are scoped to the
  iteration. Loop invariants and decreases clauses work as for Boolean loops.
- **Fallback:** `value ?? fallback` evaluates `value` once and evaluates
  `fallback` only when `value` is `nil`. The fallback may itself be optional.
- **Switching:** `.none`, `nil`, `.some(let value)`, `case let value?`, payload wildcards, and
  `default`, with one pattern per arm.
- **Comparison:** `== nil` and `!= nil` test whether a value is present.
  Comparing two optional values also requires supported equality for their
  wrapped type.

Contracts support the same operations. Assertions can use variables bound by
`if let`, `guard let`, and `while let` where they are in scope. Dafny checks value access and
arithmetic safety on the branches where they execute; no extra non-nil
precondition is added.

Unsupported: `map` / `flatMap`, chained mutation or unmodeled member calls,
custom optional initializers, and custom optional operators.
Optional support uses Swift's standard-library type;
user-defined generic types remain outside this subset.

### Integer model

| Entry point | Default |
| --- | --- |
| Unconfigured single-file `gen` / `check` | `swiftChecked` |
| Configured module, without an `integerModel` entry | `mathematical` |

Configured modules can choose either model in `lemmaswift.toml`.

- `swiftChecked` generates obligations for executable integer bounds and
  supported array-length growth. Supported stored field types retain these
  bounds in their datatype representation.
- `mathematical` uses unbounded integers and does **not** prove Swift overflow
  safety.
- Specification arithmetic is mathematical in both models.
- Division/remainder use truncation toward zero, not Dafny's Euclidean division.
  Executable division requires a nonzero divisor; checked mode also excludes
  the signed-minimum divided by `-1` overflow case.

### Strings

`textProfile = "asciiNoCR"` enables Swift `String` through the source type
mapper. A string can be a parameter, result, local, stored-record field, enum
payload, or array element. Ordinary non-interpolated literals are decoded with
SwiftSyntax and rejected if they contain non-ASCII scalars or carriage return.

The admitted equality operations are compiler-bound Swift `==` and `!=`.
`[String].contains(value)` is modeled as sequence membership using that same
equality, rather than being lowered through an unrelated Dafny equality rule.
This supports label matching and tag membership without converting strings to
byte arrays. Every reachable string still carries the profile's ASCII/no-CR
premise; LemmaSwift does not insert a runtime validation check.

The complete-module renderer still rejects `utf8Bytes`, `unicodeNFC`, and
`grapheme` while their frontend migration is pending. `Character`, string
interpolation, and other String APIs are also outside the current source subset.

## Contracts and trust

Supported function directives are `//@ verify`, `//@ pure`, `//@ requires`,
`//@ ensures`, `//@ decreases`, and `//@ type`. `//@ contract` is descriptive
text, not a proof obligation. Function directives can appear immediately above
the function or at the uninterrupted beginning of its body.

Supported proof expressions include:

- `\result` in postconditions;
- implication `==>` and Boolean equivalence `<==>`;
- `===` / `!==` as aliases for supported equality/inequality;
- `forall(i, predicate)` and `exists(i, predicate)`, with `int` as the default
  domain, or explicit `i: int` / `i: nat` binders;
- the supported arithmetic, Boolean, array, and stored-field expressions above;
- `.length` rewritten to `.count` in the specification dialect.
- an exhaustive enum or optional `switch` as the complete proof expression,
  with one expression per arm. Associated-value bindings are visible only in
  their arm and lower to a Dafny match rather than an unchecked destructor.

Contracts can call selected `//@ pure` free functions using positional
arguments, such as `predicate(value)`. The corresponding Swift parameters must
be unlabeled, such as `_ value: Int`.

In specification expressions, `undefined` is an alias for Swift `nil`.

`//@ type binding int` or `//@ type binding nat` refines a supported `Int`
parameter/local; `//@ type \result nat` refines an `Int` result. These are
verification refinements, not changes to Swift's type system.

`//@ invariant` and `//@ decreases` can appear immediately before a supported
`while` loop or at its body prefix. `//@ assert` creates an obligation;
`//@ assume` introduces an unchecked premise and is emitted as
`assume {:axiom}`. Preconditions and assumptions are not runtime checks inserted
into the Swift program.

Ordinary selected functions emit Dafny methods. `//@ pure` functions emit a
logical function with a `by method` implementation; the logical body is derived
when supported, otherwise the generator leaves a companion logical-body slot
for an authored proof definition. Pure postconditions are emitted in companion
lemmas. A `//@ pure` annotation is not permission to trust an arbitrary body.

The annotation reader recognizes `//@ extern` on bodyless protocol requirements,
but the current frontend does not connect those requirements to trusted-call
translation. Do not use the parser's acceptance as a claim of extern support.

## Backend work and future support

The following are separate from the current source subset:

| Existing component or design | What it does not establish |
| --- | --- |
| Nominal catalog tests for equality and hashability | Record/enum equality or `Hashable`-based collections in the full translator. |
| Set/map, range-loop, and text IR/backend cases | Acceptance of the corresponding Swift source forms. |
| Unicode resources and text-model tests | Swift `String` / `Character` verification, or compatibility with every host's grapheme segmentation. |
| Annotation tests for additional declaration/loop placements | Support for translating all of those declarations or loops. |

The [historical toolchain design](../DESIGN.md) records the older implementation.
Broader work is described in the
[generics](../DESIGN_SWIFT_GENERICS.md),
[strings](../DESIGN_SWIFT_STRINGS.md), and
[Hashable](../DESIGN_SWIFT_HASHABLE.md) designs. These are design references,
not evidence that the current frontend implements every stage. Updating this
status page does not implement or remove a language feature.

## Evidence and environment

The current gate is [tools/check.sh](../tools/check.sh):

- [test-verification.sh](../tools/test-verification.sh) checks selected functions,
  generic calls, arithmetic, names, structs/enums, and both proof and translation
  failures; [generic-collections.swift](../tools/fixtures/generic-collections.swift)
  exercises local-array replacement/removal.
- [test-structs.sh](../tools/test-structs.sh) checks runtime examples, unsupported
  record behavior, argument evaluation order, and real cross-file Dafny proofs.
- [test-enums.sh](../tools/test-enums.sh) checks Swift execution, unsupported
  enum/pattern operations, false payload assertions/refinements, and real
  cross-file Dafny proofs.
- [test-optionals.sh](../tools/test-optionals.sh) checks Swift execution,
  unsupported operations, compiler-selected identities, cross-file proofs, and
  one-time operand evaluation. [optionals.swift](../tools/fixtures/optionals.swift)
  and the optional failure fixtures also run through the CLI verification gate.
- [test-closures.sh](../tools/test-closures.sh) checks the inline array callback
  subset, including empty/repeated matches, least-index contracts, map/filter
  order, reduction order and accumulator safety, read-only captures,
  skipped/reached safety obligations, custom overload refusal, deterministic
  cross-file emission, and one-time receiver/initial-value evaluation.
- [test-annotations.sh](../tools/test-annotations.sh) checks attachment,
  specification rewrites, and quantifier proofs.
- [test-nominals.sh](../tools/test-nominals.sh) and
  [test-text.sh](../tools/test-text.sh) exercise components independently.
  [test-workspace.sh](../tools/test-workspace.sh) uses a stub renderer for
  proof-file handling. Those tests alone do not establish frontend coverage.

The exercised environment is 64-bit macOS, Apple Swift 6.3.2,
SwiftSyntax 603.0.2, and Dafny 4.11.0. Swift 6.4 and Linux integration have not
been validated here. Historical example/case-study proof parity remains
unfinished; passing the focused suite is not a claim that every application
or historical proof workspace verifies.
