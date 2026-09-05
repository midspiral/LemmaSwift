# Semantic translation

How Swift becomes Dafny, which claim each integer model proves, and where the current translation
deliberately differs from LemmaScript.

## 1. The proof claim

LemmaSwift has two module-wide integer models. The selected model is part of the proof input, not a
presentation preference.

| model | successful verification establishes |
|---|---|
| `mathematical` (default) | The unbounded-integer abstraction satisfies the contract and cannot take the non-overflow traps modeled by the translation, such as an out-of-range subscript or division by zero. Correspondence with an actual Swift execution is conditional on that execution not overflowing. |
| `swiftChecked` | For every admitted Swift input satisfying the contract, supported trapping integer operations do not overflow, other modeled traps do not occur, and the result satisfies the contract. |

Both claims exclude calls that violate an author's `requires` clauses and properties the author did
not specify. A declaration marked `//@ extern` and a statement marked `//@ assume` remain explicit
trusted assumptions rather than proved facts.

The mathematical model is intentionally an abstraction of Swift overflow behavior. It is useful
because most algorithmic contracts and LemmaScript proofs are naturally statements over
mathematical integers. It is never presented as proving overflow safety: generated headers, CLI
reports, and manifests name the model.

The rules behind both profiles are:

1. A semantic difference that belongs to the selected claim is encoded exactly, made a proof
   obligation, or refused. It is not approximated because the source and target syntax look alike.
2. Restrictions such as the current ASCII string model are visible preconditions, never hidden
   assumptions.
3. Specification expressions denote mathematics. Runtime overflow machinery never changes the
   meaning of `requires`, `ensures`, invariants, decreases clauses, assertions, or assumptions.
4. Every trusted fact and every translation profile is visible in the generated artifact.
5. Unsupported constructs fail with a source location rather than disappearing during lowering.

## 2. Where the model enters the pipeline

```text
lemmaswift.toml
  │ selects one integer model per Swift module
  ▼
Swift source → Raw IR → Typed IR → Verification IR
                                      │ carries integerModel
                                      ▼
                                  Dafny emission
                                      │
                                      ▼
                    source-owned .dfy.gen + .dfy pairs
                       + one support .dfy + dfyconfig.toml
                       + proof-manifest.json
```

The frontend and semantic resolver still type Swift `Int` and `UInt8` as bounded source-language
types. The selected interpretation is attached during verification lowering, carried by
`VerificationModule`, and consumed by the Dafny backend. This keeps source typing separate from the
claim a proof run chooses to establish.

Every configured source is parsed and retained as a path/hash input. Before type resolution,
LemmaSwift selects every `//@ verify` declaration as a root and follows calls and type references
to reachable `//@ extern` callables and struct/enum shapes. A call to an unannotated or contract-only
declaration still fails closed; an unrelated app declaration outside the admitted subset does not
become a proof obligation merely because it shares the Swift module.

Typed IR and Verification IR each store the resulting datatypes and callables in one tagged
declaration sequence. The resolver orders source files deterministically by path and declarations
within each file by their UTF-8 source positions; lowering and Dafny emission retain that sequence
unchanged.
Consequently a Swift function, struct, and second function remain in that order in the generated
Dafny instead of being regrouped or alphabetized. Swift has no meaningful declaration order
between different files, so path order is the stable module-wide convention. Name allocation,
declaration shape, helper requirements, and dependency analysis all run over that complete graph
before output is partitioned by owner source.

Per-source files are editing and ownership boundaries, not Dafny namespaces. Their declarations
are emitted at the project top level, while demand-driven helpers are emitted once in
`__LemmaSwiftSupport.dfy`. The configured module's `dfyconfig.toml` explicitly names the support
file and every owned manual `.dfy`; generated baselines and unrelated files are not inputs. Dafny
therefore resolves cross-file and mutually recursive declarations as one program without a
per-file import graph. Different configured modules receive different project files and are
verified separately.

Swift enums become Dafny datatypes with one constructor per case. Associated values of verified
types become positional constructor fields; payload construction is checked for arity, labels, and
types. In `swiftChecked`, constructor-sensitive validity predicates preserve bounds and other type
restrictions across the sum-type boundary. An exhaustive Swift `switch` becomes a Dafny `match`;
immutable payload bindings become constructor-pattern binders and `_` stays a wildcard. Semantic
resolution rejects a non-enum subject, unknown, repeated, mislabeled, wrong-arity, or missing cases
before lowering. Grouped payload-free Swift cases are expanded into equivalent match arms.

An `Int`- or `UInt8`-backed raw enum keeps that same finite datatype representation. Resolution
computes every case's integer—honoring explicit decimal literals and Swift's zero/previous-plus-one
inference—and rejects duplicates, overflow, and out-of-range `UInt8` values. It carries the raw type
and complete constructor/value table through Typed and Verification IR. Reading `.rawValue` emits a
total constructor match. Calling the synthesized `Enum(rawValue:)` emits a finite conditional lookup
whose result is `Some(case)` for assigned integers and `None` otherwise. Thus raw conversion is
available without weakening the enum into an unrestricted integer or changing switch
exhaustiveness. Payload-bearing raw enums, string/character, floating-point and other integer raw
types, non-decimal or computed raw expressions, generic and indirect enums, and advanced patterns
are refused rather than erased.

### 2.1 Unconstrained generic free functions

The dedicated [generic free-function design](../DESIGN_GENERIC_FREE_FUNCTIONS.md) records the
implemented declaration boundary, missing capabilities, and invariants. The future semantics for
constraints and calls are in [DESIGN_SWIFT_GENERICS.md](../DESIGN_SWIFT_GENERICS.md).

LemmaSwift admits one parametric declaration shape: an unconstrained free function selected with
`//@ verify`. Its ordered type parameters survive as scoped type variables through Raw, Typed, and
Verification IR and become bare Dafny parameters:

```swift
//@ pure
//@ verify
func singleton<Element>(_ value: Element) -> [Element] {
  return [value]
}
```

```dafny
function singleton<Element>(value: Element): seq<Element>
```

Every type parameter must occur in a value parameter. Dafny can then infer the bare `<Element>`
parameter in the backend-generated self-application used by a function-by-method companion lemma.
Swift-source calls do not produce Typed IR in this initial admission. A return-only type parameter
is refused rather than left to backend guesswork.

The type variable is opaque. A body can transport its values through admitted operations such as
array construction, append, indexing, optionals, and return, but it cannot use integer operations
or equality on the variable itself. In particular, Swift equality may be a custom `Equatable`
implementation, so mapping unconstrained `Element` equality to Dafny's structural equality would
be unsound. LemmaSwift refuses it instead of adding a Dafny `(==)` characteristic.

Constraints and conformance semantics are not represented in the current IR. An inline
constraint, parameter pack, or generic `where` requirement is therefore rejected by frontend
eligibility rather than erased. Generic methods, initializers, nominal types, and `//@ extern`
declarations also remain outside this admission. A generic extern has no verified body from which
Swift type-validity obligations could be established for arbitrary instantiations.

The declaration boundary includes inherited lexical scope. A method nested in `Box<Element>` is
rejected even when the method declares no type parameters itself, because Swift still resolves
`Element` through the owner. The check uses the complete Raw declaration graph before reachability
filtering, so a selected static method cannot lose the generic nominal that defines its scope.
Class- and actor-owned callables are also rejected because reference identity, isolation, and
dynamic owner semantics are not represented. Likewise, a selected extension callable is admitted
only when its target resolves to an exactly named, unqualified same-module non-generic struct or
enum. Module-qualified target spellings fail closed because a same-named top-level nominal may own
that prefix. Extensions of classes, actors, protocols, imported types, and unresolved targets are
refused: the current model cannot represent their owner semantics, and SwiftSyntax alone cannot
prove that an unknown target contributes no implicit generic parameters.
This does not change the explicit trust boundary for a concrete protocol requirement marked
`//@ extern`; that declaration shape remains supported directly on the protocol.

Swift-source calls to an admitted generic free function are refused with
`semantic.generics.call-unsupported`. Imports and Swift's implicit standard library are not complete
Raw declarations, and even a module-qualified spelling can select a static member on an implicitly
available Swift type rather than the extracted free function. Generic helpers are therefore
verified as standalone declarations until the frontend carries compiler-resolved declaration
identities. Backend-generated self-application in a function-by-method companion lemma is not a
Swift-source call and remains inferable from the helper's value parameters.

The generic declaration boundary is module-wide. Any explicit import refuses generic verification
because imported types, overloads, and extensions can change a signature or body while remaining
absent from Raw IR. Likewise, the syntax-only frontend does not expand plugins or resolve an
attribute's macro role. It records any attribute or freestanding declaration macro as
declaration-expansion risk, and semantic resolution refuses every selected generic free function
in such a module. Treating all attributes as potential macros is conservative, but it is the only
syntax-only boundary that does not silently verify the pre-expansion program.

Separately, if any selected or external callable shares its qualified name with another callable
in the complete extracted module, predeclaration rejects that overload set before reachability can
discard the unannotated competitor. The verifier never substitutes its own dispatch for Swift's
overload ranking.

The complete Raw declaration namespace also controls callable and user-type lookup. Resolution
walks actual Raw parent links, and the first extracted root blocks later scopes even when it is an
unannotated property, alias, type, or callable absent from the proof model. A member declared in
`extension Outer.Inner` therefore probes `Outer.Inner.name` and file-scope `name`, but never
`Outer.name`; the extension is not lexically nested in `Outer`. Qualified calls and receiver-typed
instance dispatch keep their exact owner. Protocol requirements marked `//@ extern` require an
explicit qualified reference: a bare-name suffix fallback cannot be sound when imports and the
implicit standard library are absent from Raw extraction.

Inside an admitted instance member, ordinary parameters and locals are searched before implicit
`self`, matching Swift shadowing. A remaining bare name may resolve to a stored field projection or
to a selected computed property on the receiver's exact nominal type. The callable table retains
the source declaration kind, so property access and method-call syntax cannot be interchanged just
because both lower to Dafny functions.

In `swiftChecked`, `[Element]` still receives the Swift `Int` length bound, but the compiler does
not invent an element-range or text-validity predicate for opaque `Element`. Concrete uses retain
their concrete expression types and must prove the corresponding obligations from the verified
generic body and their actual inputs. This is why the initial feature is restricted to verified
bodies and excludes generic extern contracts.

This support is independent of body shape. An expression-shaped generic body emits as an
ordinary function. An imperative `//@ pure` helper such as indexed-loop `setAt<Element>` emits as
`function by method` and still has the existing additions-only logical-body slot described in §9;
generic support does not synthesize that LS-02 proof definition.

The workspace copies the selection into every source unit, generated artifact report, and manifest
entry. Changing it produces `staleIntegerModel` until the proofs are regenerated. The generated
header says either:

```text
Integer model: mathematical; Swift overflow safety not verified.
```

or:

```text
Integer model: swiftChecked; Swift overflow safety is a proof obligation.
```

## 3. Selecting an integer model

The setting belongs to a `[[modules]]` table. If omitted, it defaults to `mathematical`.

```toml
version = 1

[[modules]]
name = "Core"
sourceRoot = "Sources/Core"
proofRoot = "Proofs/Core"
integerModel = "mathematical" # or "swiftChecked"
```

There is currently no per-declaration override. That avoids silently composing calls proved under
different runtime claims.

### 3.1 Mathematical mode

Swift integer types lower to Dafny `int`, with no generated `InInt64` or `InUInt8` clauses on
parameters, results, fields, sequence elements, sequence lengths, or loop locals. Executable `+`,
`-`, `*`, and unary `-` emit as native Dafny arithmetic. Array append emits native sequence
concatenation and does not require that the new length fit `Int`.

The profile is not wrapping arithmetic. It proves an unbounded mathematical program. For a real
Swift run, use its functional conclusion only when that run does not overflow, or select
`swiftChecked` when overflow freedom must be part of the proof.

Operations whose semantics differ independently of overflow stay exact. In particular, indexing
still has an in-range precondition, division still requires a nonzero divisor, division and
remainder truncate toward zero, closed ranges retain Swift's construction check, and bitwise
operations retain fixed-width bit-pattern behavior.

The source spellings `Int.min`, `Int.max`, `UInt8.min`, and `UInt8.max` resolve to typed integer
constants in both contracts and executable bodies. They then lower through the ordinary integer
literal node, preserving the receiver's source type while avoiding duplicated decimal bounds in
Swift source.

Swift's direct `-9223372036854775808` spelling is parsed as one `Int64.min` literal before the
positive magnitude reaches the IR's `Int64` carrier. Valid underscore grouping is normalized the
same way. The value therefore emits directly in both profiles rather than becoming executable
unary negation; the parenthesized `-(9223372036854775808)` form remains rejected as it is by Swift.

### 3.2 Swift-checked mode

This profile retains the current explicit encoding of Swift bounds. A Swift integer becomes Dafny
`int` plus an `In<Type>` predicate:

```dafny
const Int64Min: int := -9223372036854775808
const Int64Max: int := 9223372036854775807

ghost predicate InInt64(value: int) {
  Int64Min <= value <= Int64Max
}
```

Parameters receive range preconditions, results receive range postconditions, and the obligations
recurse through compound values. Executable trapping arithmetic uses a checked helper whose
precondition is the corresponding runtime-safety condition:

```dafny
function AddInt64(left: int, right: int): int
  requires InInt64(left)
  requires InInt64(right)
  requires InInt64(left + right)
{
  left + right
}
```

Thus a body expression `value + 1` becomes `AddInt64(value, 1)`, and Dafny must prove both operands
are Swift values and that the result fits. Subtract, multiply, and negate state the same complete
domain locally; division, remainder, bitwise, and shift helpers already do so. The helper encoding
is the current design baseline. The
[Swift-checked design audit](../DESIGN_SWIFT_CHECKED.md) validates its core behavior, records its
confirmed limitations, and explains why a boundary-only subset-type replacement would miss
intermediate overflow.

### 3.3 Specifications are mathematical in both modes

Contracts are not executed by Swift. Given:

```swift
//@ ensures \result == value + 1
```

both profiles emit ordinary specification arithmetic:

```dafny
ensures Rules_incremented(value) == value + 1
```

In `swiftChecked`, the Swift body may still contain `AddInt64(value, 1)`. That helper establishes
that the executable operation is safe; it is not the meaning of addition in the postcondition.
The same rule applies to loop invariants, decreases clauses, `//@ assert`, and `//@ assume`.

At a contract or invariant boundary, only the outer logical-and spine is structural. For example:

```swift
//@ requires 0 <= index && index <= values.count
```

becomes:

```dafny
requires 0 <= index
requires index <= |values|
```

The clauses stay in left-to-right source order, so a later indexed expression can rely on bounds
established by earlier clauses just as it could in the original short-circuit conjunction. A
conjunction nested under implication, quantification, disjunction, or negation is not split.
Compiler-generated parameter, result, and loop-local type obligations use the same
one-fact-per-clause form.

### 3.4 `int`, `nat`, and typed binders

The Swift runtime type remains `Int`, but `//@ type name nat` emits the named Dafny binding as
`nat`; `//@ type name int` spells the default explicitly. Parameters, `\result`, and `let`/`var`
local bindings may be refined. Resolution proves that the target exists and has Swift type `Int`
before the refinement reaches Verification IR, so an annotation is never accepted and then
dropped.

Specification quantifiers follow the same shared types. An untyped binder defaults to `int`, while
`forall(index: nat, ...)` and `exists(value: int, ...)` retain their explicit binder type through
parsing, resolution, lowering, and Dafny emission. Any other binder type is a source-located error.

## 4. Arithmetic whose native Dafny meaning differs

### Division and remainder

Dafny integer division is Euclidean; Swift truncates toward zero. For example, `-7 / 2` is `-3` in
Swift and `-4` under Dafny's native operator. Emitting `/` directly would therefore be wrong even in
mathematical mode.

Mathematical mode and specification expressions use the LemmaScript-aligned helpers
`JSTruncDiv` and `JSRem`:

```dafny
function JSTruncDiv(a: int, b: int): int
  requires b != 0
{
  var q := (if a < 0 then -a else a) / (if b < 0 then -b else b);
  if (a < 0) != (b < 0) then -q else q
}
```

`JSRem` similarly gives the remainder the dividend's sign. In executable `swiftChecked` code,
`DivideInt64` and `RemainderInt64` are trap-checking wrappers around those same shared value
definitions. They additionally require bounded operands and rule out `Int64Min / -1`, whose
mathematical result is not representable in Swift. Using one value definition keeps executable
results and mathematical specifications directly connected.

### Fixed-width bit operations

Bitwise AND and left shift use the source integer type's fixed-width two's-complement bit pattern
in both profiles. They do not become unbounded mathematical operators merely because overflow
checking is disabled. The current helpers therefore retain operand range preconditions and left
shift requires `0 <= amount < bitWidth`; these obligations may still appear in a mathematical
module that uses bit operations.

## 5. Bounds cross compound values in `swiftChecked`

A range check is incomplete if it constrains only a top-level parameter and forgets the integers
inside it. One exhaustive traversal derives every checked-mode obligation:

| source type | generated checked-mode obligation |
|---|---|
| `Int`, `UInt8` | `InInt64(x)` / `InUInt8(x)` |
| `[T]` | `InInt64(|s|)` and every element's obligation under a quantifier |
| `T?` | the wrapped obligation guarded by `x.Some?` |
| struct | every stored field's obligation |
| `String` | by text profile: `asciiNoCR` — an `Int64` length bound plus the ASCII-without-CR restriction below; `utf8Bytes` — an `Int64` bound on the UTF-8 byte count, and no domain restriction |

Nesting composes. A sequence of structs containing integers receives both its length bound and a
quantified field bound. Quantifier binders are numbered by depth so nested sequences do not shadow
one another.

A recursive struct cannot be described by infinitely expanding those paths. When a recursive
datatype component can reach an actual restriction, LemmaSwift emits one source-owned least
predicate per component member:

```dafny
least predicate ValidNode(node: Node) {
  InInt64(node.value)
  && InInt64(|node.children|)
  && forall i | 0 <= i < |node.children| :: ValidNode(node.children[i])
}
```

Least predicates express the positive inductive definition directly and remain valid through
deeper shapes such as `[[Node?]]`, where a simple `decreases node` clause is insufficient for
Dafny's syntactic termination check. Parameters require the predicate, results ensure it, and
constructors, projections, calls, assignments, and loop invariants transfer it like any other
generated type obligation. Mutually recursive predicates are emitted with their owning datatypes
and verified together by the one module project.

Mathematical mode runs the same traversal but omits integer and length bounds. Restrictions not
about overflow, notably the current string restriction, remain. An integer-only recursive carrier
therefore receives no unnecessary validity precondition, while a recursive carrier containing
text preserves the ASCII restriction at every descendant.

An admitted Swift optional uses the same shared helper declaration as LemmaScript:

```dafny
datatype Option<T> = None | Some(value: T)
```

Swift's contextual promotion from `T` to `T?` is represented explicitly rather than treated as
type equality: Typed IR and Verification IR each carry one optional-injection node per promoted
layer, and Dafny emits each layer as `Some(value)`. An expression already having the expected
optional type is unchanged, while `nil` remains `None`; this keeps `Some(None)` distinct from
`None` for nested optionals.

Like `JSTruncDiv` and `JSRem`, this declaration is emitted only when the module uses it. The exact
optional declaration and the arithmetic helpers' names, contracts, and bodies are pinned by
backend tests.

## 6. Strings

Dafny's `string` is a sequence of `char`, one Unicode scalar each under the pinned
`unicode-char = true`, compared as a sequence. Swift `String` is a sequence of grapheme clusters
compared by canonical equivalence. Which operations keep their meaning is decided by the module's
text profile, a named and versioned input to every proof
([DESIGN_SWIFT_STRINGS.md](../DESIGN_SWIFT_STRINGS.md)).

Under `asciiNoCR`, equality and count agree with Swift on ASCII with carriage return excluded, so
every `String` value carries a visible obligation that all elements are below 128 and are not CR.
CR must be excluded because `"\r\n"` is one Swift `Character` but two Dafny characters; admitting
it would make `.count` and `|s|` disagree even though both scalars are ASCII. `==` is sequence
equality, `.count` is `|s|`, and `isEmpty`, `+`, `hasPrefix`, and `hasSuffix` are exact.

Under `utf8Bytes`, every Swift `String` is admitted and no obligation restricts the domain: a
Dafny `char` ranges over exactly the scalars a Swift `String` can hold. The profile answers only
what a scalar sequence determines — `s.unicodeScalars.count` is `|s|`, `s.utf8.count` is a
prelude `UTF8Length` summing RFC 3629 byte widths per scalar, `isEmpty` is `|s| == 0`, and `+`
routes through a `ConcatString` that carries the proved additivity lemma for the byte count.
Swift's `==`, `.count`, `hasPrefix`/`hasSuffix`, and String-keyed sets and dictionaries are
refused, because canonical equivalence and grapheme segmentation are not determined by the scalar
sequence. Literals decode through swift-syntax and are spelled back one `\U{...}` escape per
scalar.

Under `unicodeNFC`, the same scalar model gains Swift's `==`: `a == b` lowers to
`NFC(a) == NFC(b)`, where `NFC` is an opaque `function {:axiom}` — a trusted, versioned summary
of canonical normalization computed by the toolchain's UAX #15 implementation. Its axioms are
the properties of canonical equivalence (`IsNFC(NFC(s))`, `IsNFC(s) ==> NFC(s) == s`, emptiness
preserved) and the normal form of every literal the module spells; `ConcatString` also ensures
`NFC(a + b) == NFC(NFC(a) + NFC(b))`. The header names the trust and the tables' fingerprint.
Grapheme count, affix queries, and String-keyed collections remain refused.

Under `grapheme`, a second opaque summary, `Clusters(s): seq<string>`, carries the clusters of
every literal the module spells plus the shape of any segmentation (non-empty clusters that
flatten back to `s`). From it, `GraphemeCount` is defined as `|Clusters(s)|` and proved bounded
by `|s|`; `.count` lowers to it. `HasPrefix`/`HasSuffix` are defined as cluster-wise comparison
by `NFC`, which is how Swift compares Characters. `Character` lowers to `string` with the
obligation `|Clusters(c)| == 1`, and a literal in Character position is admitted only when the
segmentation summary reads it as one cluster. The cluster APIs are definitions on `Clusters`:
`FirstCluster`/`LastCluster` (an `Option`), `PrefixClusters`/`DropFirstClusters`/`DropLastClusters`
(flattened cluster slices with `requires 0 <= n`, Swift's trap condition, clamped as Swift
clamps), and `ContainsCluster` (some cluster normal-form-equal to the Character); two axiom
lemmas state that segmentation is stable under cutting at a cluster boundary.

Interpolation lowers to the profile's concatenation over the segments: text segments are
literals, a `String` is itself, a `Character` is its string, an integer is `IntToString(n)` — a
Dafny function proved to yield decimal ASCII, so the ASCII-no-CR obligation and normalization's
ASCII fixed point both follow — and a `Bool` is `BoolToString(b)`. A String raw enum's
`rawValue` projects its literal and `E(rawValue:)` is a first-match chain compared by the
profile's equality, `==` or `NFC(...) == NFC(...)`.

In `swiftChecked`, the obligation also bounds the length to `Int64` — `|s|` under `asciiNoCR`,
`UTF8Length(s)` under `utf8Bytes`, which bounds `|s|` as well — and concatenation's precondition
is the combined length's bound, Swift's own trap condition. Mathematical mode omits those bounds;
the profile's semantic restrictions apply in both. Standalone Swift `Character` remains outside
the verified source subset.

## 7. Sequences

Swift `[T]` becomes Dafny `seq<T>`.

### Indexing

Swift and Dafny both require an index to be in range. LemmaSwift therefore emits native Dafny
indexing directly in executable bodies and specifications:

```dafny
values[index]
```

Dafny requires `0 <= index < |values|` wherever that expression must be well formed, which is
exactly the proof obligation needed to rule out Swift's trapping subscript. This is independent of
the integer model: mathematical mode omits overflow bounds, not index bounds. No `SeqIndex` or
`SeqExtensional` helper is generated; pointwise sequence facts use Dafny's native extensionality.

### Element replacement

For a mutable plain local, Swift's value-semantic assignment

```swift
result[index] = value
```

becomes an explicit trap obligation followed by immutable sequence update and local rebinding:

```dafny
assert 0 <= index < |result|;
result := result[index := value];
```

The update preserves the sequence length and every element except `index`; Dafny's native sequence
theory proves those frame facts. The explicit assertion makes the source operation responsible for
its own bounds proof in both integer models. Parameters, immutable locals, property paths, and
nested subscript targets are not admitted mutation bases.

### Append and length

Mathematical mode emits:

```dafny
result := result + [value];
```

It has no generated `Int.max` precondition. `swiftChecked` emits the same concatenation after a
local proof obligation:

```dafny
assert InInt64(|result| + 1);
result := result + [value];
```

This proves that the new count remains representable as Swift `Int` without introducing an append
helper into the program's terms. Checked-mode sequence parameters, results, and loop-carried
locals also retain their length and element bounds.

## 8. Equality and structs

Dafny compares datatypes, sequences, and optionals structurally. Swift compares them using their
`Equatable` conformance. Compiler-synthesized equality is structural and can be translated;
hand-written `==` may ignore fields or apply arbitrary logic.

Equality is therefore admitted only when it is structural all the way down. A struct that declares
its own equality is refused rather than silently given Dafny datatype equality.

An unconstrained generic type parameter also fails this test: Swift may instantiate it with a type
whose equality is custom, while a bare Dafny type parameter would use the prover's equality.

An admitted Swift struct becomes a one-constructor Dafny datatype, and a stored-property read
becomes a datatype destructor. In `swiftChecked`, the range traversal in §5 reaches through every
field, using a named validity predicate at recursive boundaries. In mathematical mode, the
datatype still carries the same mathematical values but no integer range clauses are added.

Instance methods are translated as declarations with a leading `self` parameter. This is faithful
for the current immutable-struct subset; mutating and reference-identity semantics remain refused.

## 9. Control flow

A body that can be reduced to one expression becomes a Dafny `function`. Early-return and guard
shapes become nested `if/then/else` expressions when that preserves Swift evaluation order.
Reassignment, array replacement, append, and loops normally require a Dafny `method`, which means the declaration
cannot be called from a specification. An explicit `//@ pure` changes that statement-shaped case
to `function ... by method`: the generated method block retains the Swift control flow while the
logical function body is filled as an additions-only proof-workspace edit. Expression-convertible
bodies are functions with or without the marker.

Author-written postconditions on a Dafny function are emitted on a `<name>_ensures` companion
lemma. `\result` becomes the function's self-application there. Companion names are freshened with
apostrophes away from every source callable and datatype, so generation is deterministic without
capturing a user name. This matches the LemmaScript proof anchor instead of silently omitting a
postcondition that Dafny cannot place directly on an empty logical body.

A value-returning method names its Dafny out-parameter `res`. If a parameter, local,
specification binder, or referenced declaration in that method already uses `res`, the generated
name is `res'` so it cannot capture or shadow source meaning. Swift returns stay direct Dafny
returns (`return expression;`). A return whose expression calls another statement-form method is
the exception: Dafny requires the call as an assignment statement followed by a bare `return;`.

Statement-form calls nested in executable expressions are normalized into fresh temporaries in
Swift's left-to-right evaluation order. `&&` and `||` keep their short-circuit boundary: a lifted
right-hand call remains inside a generated branch. A method-valued `while` condition is evaluated
inside the loop before the source body, so its postcondition remains available without being lost
at an invariant boundary. Calls from specifications still require logical function form; an
imperative declaration must be marked `pure` and emitted as `function by method` to be usable
there.

For loops use Dafny counted loops. A Swift closed range `a...b` traps when `a > b`, whereas a naive
`for i := a to b + 1` translation would admit some reversed endpoints. LemmaSwift emits the
stronger `a <= b` assertion. A sequence iteration binds a snapshot before entering the loop, as
Swift does.

In `swiftChecked`, every mutable local contributes a generated type invariant so loop iterations
cannot lose its Swift range facts. Mathematical mode omits range invariants. Author-written
invariants and decreases clauses are mathematical in both profiles.

Declaration annotations and loop clauses accept both leading and body-prefix placement, and the
two sources compose in order. At the one lexically ambiguous boundary, the enclosing construct
owns its body prefix: annotations immediately before a first nested loop describe the outer loop,
and a `decreases` immediately before a function's first-statement loop describes recursive calls.
The nested construct can be annotated at the start of its own body. This is the same attachment
rule LemmaScript applies to nested loops.

## 10. Trust

`//@ extern` emits an axiom declaration carrying its contract. Callers still prove its
preconditions; what is trusted is that the external implementation establishes its postconditions.
Every generated header lists these declarations under `TRUSTED, NOT PROVED`.

Generic externs are refused rather than added to this trust surface. Their opaque type parameters
cannot state the concrete Swift validity obligations that a caller may require, and there is no
verified body to recover them.

`//@ assume` emits `assume {:axiom}` at the exact proof point. The attribute makes the unproved step
visible and keeps Dafny's warning-as-error run from treating deliberate trust as an accidental
warning.

The selected integer model is not an axiom. It changes the translated program and the stated proof
claim, and is recorded independently of trusted declarations.

## 11. Worked integer example

```swift
//@ pure
//@ verify
//@ ensures \result == value + 1
public func incremented(_ value: Int) -> Int {
  value + 1
}
```

Mathematical mode has no range prelude or range clauses:

```dafny
function incremented(value: int): int
{
  value + 1
}

lemma incremented_ensures(value: int)
  ensures incremented(value) == value + 1
{
}
```

The current `swiftChecked` shape adds source-type and executable safety obligations while leaving
the author's postcondition mathematical:

```dafny
function incremented(value: int): int
  requires InInt64(value)
  ensures InInt64(incremented(value))
{
  AddInt64(value, 1)
}

lemma incremented_ensures(value: int)
  requires InInt64(value)
  ensures incremented(value) == value + 1
{
}
```

The first proof establishes the algorithmic equation over mathematical integers. The second also
establishes that every admitted Swift call computes that result without overflow.

## 12. Current boundaries and next steps

The profile split and whole-module project layout described here are implemented. Checked
arithmetic helpers remain the selected baseline, not merely a compatibility shape. The
[design audit](../DESIGN_SWIFT_CHECKED.md) records the permanent validation matrix and the concrete
coverage and usability issues still to fix before reconsidering that representation.

Standalone, source-unconstrained generic free-function declarations are implemented under the
fail-closed boundary in
[DESIGN_GENERIC_FREE_FUNCTIONS.md](../DESIGN_GENERIC_FREE_FUNCTIONS.md). Swift-source generic calls,
constraints, generic owners, and conformance-driven operations remain rejected.
[DESIGN_SWIFT_GENERICS.md](../DESIGN_SWIFT_GENERICS.md) defines the proposed translation for those
later capabilities and, in particular, why Swift constraints, conformances, equality, and subtyping
cannot be inferred from similarly spelled Dafny constructs.

[GEN.md](../GEN.md) sequences that hardening and the later subset expansion. The toolchain is
unreleased, so generated files, IR schemas, and manifests may change directly when evidence
supports a better translation; reference documentation and checked-in examples change with it.
