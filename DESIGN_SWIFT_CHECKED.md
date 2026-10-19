# Swift-checked verification design audit

> Historical audit: implementation paths and validation results below refer to
> the previous verifier. Current integer-model behavior and defaults are in
> [SUBSET.md](Docs/SUBSET.md#integer-model); the current tested environment is
> listed in the [README](README.md#install-and-try-it).

Status: design baseline for review. This document describes the implemented `swiftChecked`
encoding, records the evidence collected against Dafny 4.11.0 and Swift 6.1.2, and names concrete
problems before proposing structural change. It does **not** approve a subset-type rewrite.

Last validated: 2026-08-23 on 64-bit Apple Swift, with Dafny 4.11.0.

## 1. Decision

Keep the current `int` + range-predicate + checked-helper encoding as the baseline.

No soundness failure was found for ordinary arithmetic, division/remainder, array append, nested
array bounds, recursive value carriers, conditions, short-circuit expressions, or loop conditions
in the currently admitted subset. The helper representation is more verbose than mathematical
mode, but that alone is not a reason to replace it.

Work on `swiftChecked` continues from the permanent core validation matrix described in §5. The
boundary tests it called for are complete (SWC-007, §6), and the confirmed issues in §6 are
resolved except the deliberately deferred source map (SWC-004). A different representation should
be adopted only if it has a measured proof-usability or correctness advantage on the case
studies.

## 2. Proof claim

For a configured module using:

```toml
integerModel = "swiftChecked"
```

a successful check claims that, for every call whose inputs satisfy the generated Swift-type
obligations and the author's `requires` clauses:

1. every supported executable trapping operation is safe;
2. every modeled non-overflow trap, such as division by zero or invalid subscripting, is absent;
3. the result is representable by its supported Swift type; and
4. the mathematical result satisfies the author's `ensures` clauses.

The claim assumes 64-bit Swift `Int`, matching the documented subset and the current Apple case
studies. It does not cover memory exhaustion, allocation failure, unsupported Swift constructs,
compiler bugs, `//@ extern` implementations, or facts introduced with `//@ assume`. Trusted facts
remain visible in generated artifacts and Dafny's audit.

Specifications are mathematical in both integer profiles. An authored clause such as:

```swift
//@ ensures \result == value + 1
```

means mathematical addition. Only the executable Swift body receives overflow obligations.

## 3. Current encoding

### 3.1 Values carry explicit obligations

Supported Swift integers are represented by Dafny `int`. Their finite-width meaning is stated by
generated predicates:

```dafny
const Int64Min: int := -9223372036854775808
const Int64Max: int :=  9223372036854775807

ghost predicate InInt64(value: int) {
  Int64Min <= value <= Int64Max
}
```

The backend derives obligations at every reachable position:

| Swift value | Generated obligation |
|---|---|
| `Int` | `InInt64(value)` |
| `UInt8` | `InUInt8(value)` |
| `[T]` | bounded `count`, plus `T`'s obligations for every element |
| `T?` | `T`'s obligations when the value is `Some` |
| struct | every stored property's obligations |
| enum | a constructor-sensitive validity predicate carrying each payload's obligations |
| `Set<E>`, `[K: V]` | bounded `count`, plus the key's and value's obligations for every entry |
| `String` | by text profile: an `Int64` bound on `\|s\|` plus the ASCII-without-CR domain under `asciiNoCR`; an `Int64` bound on `UTF8Length(s)` and no domain restriction under the other three |
| `Character` (`grapheme`) | the `String` obligation plus `\|Clusters(c)\| == 1` |
| mutable local crossing a loop | the same obligations as generated loop invariants |

The complete traversal, including recursive carriers, is the table in
[SEMANTIC_TRANSLATION.md §5](Docs/SEMANTIC_TRANSLATION.md); this one lists the shapes the checked
audit exercised. Parameters receive `requires` clauses and results receive `ensures` clauses. Calls therefore
transfer the Swift-type facts between generated declarations. Array literals, struct
construction, local initialization, and assignment must establish the corresponding facts from
their operands.

### 3.2 Executable arithmetic makes traps into preconditions

Ordinary executable arithmetic calls a generated helper whose precondition is the missing Swift
runtime check:

```dafny
function AddInt64(left: int, right: int): int
  requires InInt64(left)
  requires InInt64(right)
  requires InInt64(left + right)
{
  left + right
}
```

Thus `(value + 1) - 1` becomes nested checked calls. The inner addition must fit even if the final
mathematical value is representable; this matches Swift, which traps before evaluating the outer
subtraction.

| Swift operation | Dafny encoding |
|---|---|
| `+`, `-`, `*`, unary `-` | checked helper requiring bounded operands and a fitting result |
| `/`, `%` | truncation-toward-zero helper; nonzero divisor and `Int.min / -1` obligations |
| `&` | fixed-width bit-vector helper |
| `<<` | fixed-width helper, currently restricted to `0 <= amount < bitWidth` |
| `array[index]` | native `sequence[index]`, whose Dafny well-formedness check proves the bounds |
| `array[index] = value` | explicit bounds assertion followed by native `sequence := sequence[index := value]`; length is unchanged |
| `array.append(value)` | native concatenation preceded by an assertion that the new count fits |
| closed range construction | explicit `lower <= upper` assertion |

Division/remainder and bitwise helpers remain justified even outside overflow checking because
native Dafny operations do not have Swift's semantics.

### 3.3 Control flow keeps executable obligations conditional

The expression printer distinguishes executable expressions from specifications. Arithmetic in
an `if` or `while` condition uses checked helpers; arithmetic in an invariant or postcondition is
mathematical.

Dafny's well-formedness rules keep a helper precondition on the right side of `&&` or `||`
conditional on that side being evaluated. When statement-form calls require lifting, the backend
uses an explicit branch and keeps the same short-circuit rule. Loop-condition temporaries are
evaluated inside each iteration, after the invariant is available.

A generated `function by method` carries a logical body that delegates to a separate bodyless
`<name>_pure` slot function. The slot is the intentional, additions-only proof hole: the author
supplies its definition below its declaration in the proof file, and Dafny then proves that the
checked imperative implementation computes that definition. While the slot is pending the file
still parses and `check` lists it as a worklist item (the LS-02 resolution in
[TALKTIMER_PAIN_POINTS.md](Docs/TALKTIMER_PAIN_POINTS.md)).

## 4. Why helpers remain a reasonable baseline

The current representation has one important property: every arithmetic syntax node carries its
own proof obligation without first converting the whole executable body to typed temporaries.
That is especially useful for nested expressions and short-circuit conditions.

A subset type on only parameters and final results is insufficient. Dafny 4.11.0 verifies this
shape:

```dafny
type SwiftInt8 = value: int | -128 <= value <= 127 witness 0

function FinalRangeOnly(value: SwiftInt8): SwiftInt8
  requires value == 127
{
  (value + 1) - 1
}
```

The final result is `127`, so the subtype constraint holds, but Swift traps at `value + 1`.
Making subset types sound therefore also requires a bounded temporary at **every** executable
arithmetic node, including branch-local and loop-condition expressions:

```dafny
var incremented: SwiftInt8 := value + 1;
```

That alternative is feasible—Dafny rejects the unsafe temporary—but it replaces a local helper
rule with pervasive executable-expression normalization. It is not automatically cleaner, and it
would not by itself have solved recursive carrier validity, source diagnostics, or unsupported
Swift syntax.

## 5. Validation performed

The audit used Swift sources accepted by `swiftc -typecheck`, the current LemmaSwift pipeline, and
the pinned Dafny 4.11.0 verifier.

### 5.1 Positive matrix

One `swiftChecked` module exercised:

- safe `Int` addition, subtraction, multiplication, negation, division, and remainder;
- safe `UInt8` addition;
- bitwise AND and an admitted left shift;
- an arithmetic operation used only in an `if`/boolean condition;
- guarded right operands of both `&&` and `||`;
- arithmetic reevaluated in a `while` condition;
- array append and its count obligation; and
- a struct containing nested `[[UInt8]]` values.

Dafny completed **309 verified, 0 errors**.

### 5.2 Negative matrix

A second module deliberately attempted:

- an overflowing intermediate whose final mathematical result fits;
- the same overflow on an evaluated `&&` right operand;
- append at `Int.max` count;
- `Int.min / -1`; and
- `UInt8.max + 1`.

Dafny reported one failure for each intended trap: **42 verified, 5 errors**. The failures were
the generated helper preconditions or append assertion, not unrelated postconditions.

### 5.3 Trust and alternative checks

- `dafny audit` reported **0 findings** for the positive module.
- A boundary-only subset-type encoding incorrectly verified the overflowing-intermediate example.
- Adding a typed temporary made Dafny reject that example, an unguarded short-circuit hoist, and
  append at maximum count.
- A larger subset-type feasibility fixture verified **56 obligations, 0 errors**. The alternative
  is possible; the audit does not establish that it is better.

The positive and negative modules are now permanent regression tests in
[SwiftCheckedVerificationTests.swift](toolchain/Tests/LemmaSwiftEndToEndTests/SwiftCheckedVerificationTests.swift).
The safe fixture must pass the actual verifier and report zero audit findings; the trap fixture
must make the actual verifier report all five intended errors. The subset-type experiments remain
throwaway design fixtures. The remaining trap and differential boundaries are covered in §5.7.
The enum end-to-end matrix separately verifies a `UInt8`-backed raw enum: its `.rawValue`
projection retains the `InUInt8` result obligation, while `Enum(rawValue:)` is a finite optional
lookup and introduces no arithmetic trap.

### 5.4 Recursive carrier matrix

Recursive structs now run through the same frontend and Dafny verifier rather than a hand-written
target-language feasibility fixture. The permanent matrix covers:

- a self-recursive `Node` containing `[Node]`, including construction and returning a child;
- a recursive carrier nested through `[[Node?]]`;
- mutually recursive structs, including ownership split across Swift source files;
- both integer profiles, including recursive ASCII validity in mathematical mode; and
- `dafny audit`, which reports zero findings for the recursive checked fixture.

The generated validity declarations are least predicates with only positive recursive uses. This
handles every admitted sequence/optional nesting without an axiom or a fragile syntactic
termination guess.

### 5.5 Direct minimum and division/remainder boundary matrix

The permanent boundary matrix now sends the direct decimal and underscore-grouped `Int.min`
spellings through the Swift frontend, both IR layers, and Dafny. The safe verifier fixture covers:

- `Int.min / 1` and `Int.min % 1`;
- `Int.max / -1` and `Int.max % -1`;
- every sign combination needed to pin truncation toward zero and the dividend-signed remainder;
  and
- `UInt8.max / 1` and `UInt8.max % 1`.

Dafny accepts that module with zero errors. A paired negative module fixes the divisor to zero for
both operations and both admitted integer types, and fixes signed operands to `Int.min` and `-1`
for both operations. Dafny reports exactly the six intended helper-precondition failures.

The test binary also executes the same safe operations in compiled Swift. Its reporting-overflow
operations confirm all six trap boundaries, so division and remainder no longer depend on a
target-language-only expectation.

### 5.6 Checked-helper operand-domain matrix

Add, subtract, multiply, and negate now state their complete input domains explicitly. Binary
helpers require both operands to satisfy the corresponding `In<Type>` predicate before requiring
the mathematical result to fit; negate requires its operand before requiring its negation to fit.
Division, remainder, bitwise, and shift helpers already carried operand-domain preconditions.

A permanent target-language regression calls the four ordinary helpers seven ways: each binary
operand position and the negate operand receive an out-of-domain mathematical integer chosen so
the operation's result still fits. Dafny reports exactly seven failures. The full generated
positive suite continues to verify, showing that admitted parameters, literals, intermediate
results, calls, collection elements, and loop-carried values establish the strengthened domain.

### 5.7 Subscript, range, bitwise, and shift matrix

The remaining admitted traps now run through Dafny rather than string inspection. A safe module
uses in-range subscripting and an ordered closed range and verifies with zero errors. Its paired
negative module fixes a negative index, an index equal to the sequence length, and a reversed
closed range; Dafny reports exactly those three obligations.

Bitwise AND and admitted left shifts are compared with compiled Swift at fixed-width boundaries:
signed `Int.min & 0`, `UInt8.max & 170`, `1 << 63`, and the `UInt8` high-bit/wrapping cases. The
Dafny module and native results agree. A separate module fixes excluded shift counts to `-1`, the
bit width, `Int.min`, and `UInt8`'s bit width; Swift defines those calls, while Dafny reports exactly
four failures from the deliberately narrower helper domain.

### 5.8 Case-study measurements

The three ports now verify as complete configured modules:

| case study | profile | Dafny result | additions-only lines |
|---|---|---:|---:|
| Equality | `swiftChecked` | 1,540 verified, 0 errors | 887 across two proof files |
| EvenTab | `mathematical` | 2,244 verified, 0 errors | 338 |
| Todo | `mathematical` | 2,959 verified, 0 errors | 166 |

Equality's checked proof benefits from module-wide helper ownership: its preserved certificate
reuses the generated `JSRem` instead of declaring an identical copy. The mathematical ports shed
range predicates and checked arithmetic helpers, but still need authored logical definitions for
intentional `function by method` proof slots and ordinary induction lemmas. This evidence supports
keeping the current helper encoding for checked modules; it does not show a measured advantage for
the larger subset-type rewrite.

## 6. Confirmed issues and resolutions

No confirmed issue below shows an unsafe ordinary arithmetic program being accepted. They are
resolved implementation failures, valid Swift programs outside the modeled domain, fragile helper
contracts, or material proof-usability costs.

### SWC-001 — recursive carrier traversal crashes — resolved

Historical severity: high. Resolved 2026-08-23.

This Swift program type-checks:

```swift
public struct Node {
  public let value: Int
  public let children: [Node]
}

//@ pure
//@ verify
public func identity(_ node: Node) -> Node { node }
```

The old implementation exited with status 139 because `DafnyType.integerPositions` and
`DafnyType.integerTypes` recursively expanded named fields without tracking nominal cycles. Merely
stopping at the second `Node` would have been unsound in `swiftChecked`, because descendant values
and array lengths would then have been unconstrained.

The bounded-integer collector is now cycle-safe. The backend computes the recursive datatype
components that can reach an actual type restriction and gives each member a fresh, source-owned
least predicate. For example:

```dafny
least predicate ValidNode(node: Node) {
  InInt64(node.value)
  && InInt64(|node.children|)
  && forall i | 0 <= i < |node.children| :: ValidNode(node.children[i])
}
```

Parameters, results, constructors, projections, and loop-carried locals use `ValidNode` at the
recursive boundary. Mutually recursive predicates may live in different source-owned proof files;
the module project loads each declaration once and verifies the component together. Mathematical
mode emits no predicate for an integer-only recursive carrier, so it does not accidentally narrow
that abstraction, but it does recursively preserve the restrictions a text profile imposes — the
ASCII-without-CR domain under `asciiNoCR`, and the one-cluster obligation on a `Character` under
`grapheme`; the other profiles restrict no domain, so a carrier of their strings gets no
predicate in mathematical mode.

### SWC-002 — the direct `Int.min` literal is rejected — resolved

Historical severity: medium. Resolved 2026-08-23.

Swift accepts `-9223372036854775808` as an `Int` literal. The old parser read the positive
magnitude first, could not store `9223372036854775808` in its `Int64` literal node, and reported
the token as outside the subset.

Body and specification prefix parsing now recognize exactly that directly prefixed decimal
magnitude, including valid underscore grouping, and carry the already-negative `Int64.min` value
through Typed and Verification IR. It emits as a negative literal rather than runtime negation,
so `swiftChecked` does not invent a trap for forming `Int.min`. The broader
`-(9223372036854775808)` shape remains rejected, matching Swift.

The ordinary Swift spellings `Int.min`, `Int.max`, `UInt8.min`, and `UInt8.max` are also admitted
as typed constant expressions in bodies and specifications. They lower to the same literal IR
without becoming untyped context-inferred numbers; the Todo and Equality ports therefore no longer
repeat decimal machine bounds in source contracts.

### SWC-003 — valid Swift shift counts are deliberately excluded

Severity: medium; semantic coverage, already disclosed in the subset reference.

Swift defines left shift for negative and oversized counts. On the audited toolchain:

```text
Int64(1) << -1 == 0
Int64(1) << 64 == 0
Int64(1) << 65 == 0
```

The generated helper requires `0 <= amount < 64`, so contracts fixing `amount` to `-1` or `64`
fail verification even though the Swift calls are defined. This restriction is sound but narrower
than Swift.

Compiled-Swift regressions now pin negative, oversized, and `Int.min` shift amounts for signed and
unsigned operands. The case studies need only small nonnegative counts, so the narrower verified
domain is retained rather than enlarged without a motivating proof.

### SWC-004 — overflow diagnostics lose the Swift source location

Severity: medium; proof usability. Deferred; nonblocking for the executable proof claim and case
studies.

Verification failures currently point to a generated `.dfy` call such as:

```text
Rules.dfy(...): function precondition could not be proved
__LemmaSwiftSupport.dfy(...): requires InInt64(left + right)
```

The relevant `SourceSpan` exists in Verification IR but is not represented in emitted text or a
diagnostic map. Helper-heavy output makes this particularly painful because the related location
is often the shared support artifact rather than the Swift operator.

Fix: preserve a generated-line-to-`SourceSpan` map, or emit stable source markers and translate
Dafny diagnostics before presenting them. The original Dafny transcript may still be retained for
debugging.

This is intentionally deferred. A complete fix crosses emission, additions-only proof merging,
Dafny diagnostic parsing, shared-helper attribution, and CLI reporting. The case-study pass is now
complete and confirmed both generated-file and shared-support related locations as the shapes the
mapping must translate. Current Dafny locations remain usable for debugging, and this limitation
does not weaken which programs the prover accepts. Source attribution remains required before
treating Phase 4 as a polished user-facing diagnostic milestone, but it does not block the
completed semantic evidence or ports.

### SWC-005 — ordinary helper contracts do not constrain their operands — resolved

Historical severity: low. Resolved 2026-08-23.

`AddInt64`, `SubtractInt64`, `MultiplyInt64`, and `NegateInt64` formerly required only that their
result fit. For example, Dafny verified:

```dafny
AddInt64(Int64Max + 1, -1) == Int64Max
```

even though the left operand is not a Swift `Int`. Generated programs were protected only by the
global invariant that every admitted value origin established its range.

The ordinary helpers now require every operand to be bounded as well as requiring the result to
fit. The seven-case negative regression in §5.6 proves the old hole is closed, while the complete
generated test suite proves existing call sites discharge the stronger contracts. This redundant
local check is a defense against any future missing value-origin obligation.

### SWC-006 — range facts enlarge the handwritten proof surface — measured

Severity: ergonomic; measure on case studies before redesigning.

A `ByteRows` parameter containing `[[UInt8]]` generates separate clauses for the outer length,
every inner length, and every element. The clauses recur on results and companion lemmas. This is
logically necessary with unbounded Dafny representations, but it:

- lengthens signatures and loop invariants;
- gives handwritten Dafny lemmas more preconditions to discharge;
- reserves support names such as `InInt64` and `AddInt64`; and
- makes checked generated bodies less textually similar to LemmaScript.

These are real costs, not a correctness defect. The completed measurements are recorded in §5.8.
Equality is the only checked case study and carries the largest additions-only surface, but most of
that surface is its pre-existing soundness/completeness certificate rather than generated range
plumbing. EvenTab and Todo become substantially more native-looking in mathematical mode. The
evidence does not justify the pervasive executable-temporary normalization required by subset
types, so the helper baseline remains.

### SWC-007 — the permanent executable matrix is incomplete — resolved

Historical severity: medium. Resolved 2026-08-23.

The core audit matrix in §5 invokes Dafny for acceptance and rejection across arithmetic helpers,
append, subscripting, closed ranges, nested integer carriers, direct and loop conditions,
short-circuiting, and trust audit. Division, remainder, bitwise operations, and shifts also have
compiled-Swift boundary comparisons. Every admitted trapping construct now has executable prover
evidence, and every intentionally excluded shift-count class has a paired native/verified test.

## 7. What is not currently an issue

- **Arithmetic in conditions is checked.** Both direct and loop conditions were verified.
- **Short-circuiting is preserved.** Conditional contracts for `&&` and `||` verified without
  requiring the unexecuted operand to be safe.
- **Intermediate overflow is not hidden by a fitting result.** Nested helpers rejected it.
- **Append checks the new count.** Appending at `Int.max` was rejected.
- **Recursive value carriers are supported.** Cycle-safe least predicates constrain every
  descendant through admitted array and optional nesting without adding trust.
- **Raw-enum projection retains its bound.** A `UInt8`-backed enum's resolved case values are
  range-checked during resolution and `.rawValue` returns a `UInt8`-typed verification expression.
- **Specifications remain mathematical.** Helpers appear only in executable rendering.
- **The checked prelude adds no trust.** The audited fixture had no axioms or assumptions.
- **A bodyless `<name>_pure` slot function is not an emitter bug.** It is the intended manual
  proof target; the `function by method` delegates to it, and `check` reports it until defined.
- **The 64-bit `Int` model is deliberate.** Supporting another Swift target width would require a
  separate configured proof claim, not silent host inference.

## 8. Recommended sequence

1. Retain the current helper encoding; the executable matrix and case-study measurements provide
   no reason for the deferred subset-type overhaul.
2. Design source provenance from the diagnostics observed in the case studies. Implement it before
   calling Phase 4's diagnostics polished, not as a prerequisite for semantic use.
3. Expand shift counts only when a case study needs Swift's broader behavior and can pin the new
   rule with native and Dafny tests.

The default decision remains: retain the existing checked helpers. A future encoding must prove
the same operation-by-operation safety, preserve Swift evaluation order, keep specifications
mathematical, improve at least one measured case-study outcome, and introduce no new trusted fact.
