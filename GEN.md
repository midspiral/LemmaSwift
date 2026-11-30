# Dafny generation roadmap

> Historical & forward-looking design roadmap: for what the current `tools/`
> verifier accepts and emits today, start with [README.md](README.md),
> [Docs/SUBSET.md](Docs/SUBSET.md), and [Docs/CODEBASE_MAP.md](Docs/CODEBASE_MAP.md).

Status: forward-looking design. The existing README and files under `Docs/` describe what
LemmaSwift does today. This document records what generation should become; those user-facing
documents must change in the same commits that implement the corresponding behavior.

LemmaSwift has not been released, so this roadmap chooses the best translation directly. Existing
configuration, IR schemas, generated files, manifests, and manual proofs may all be replaced. No
compatibility flags, migrations, or deprecation cycle are required.

## 1. Direction

Generated Dafny should be as close to LemmaScript's Dafny as the source-language semantics allow.
For the same mathematical algorithm, a reader should see the same declarations, contracts,
control flow, and native Dafny expressions. Swift-specific machinery belongs only where Swift and
the shared mathematical model genuinely differ.

The main decisions are:

1. Mathematical integers are the default verification model. Proving Swift overflow safety is an
   optional, module-wide mode.
2. Specification expressions are mathematical in every mode. Runtime overflow checks never leak
   into `requires`, `ensures`, invariants, or decreases clauses.
3. Native Dafny operations are preferred over helper wrappers when Dafny already creates the
   required proof obligation.
4. LemmaScript annotation syntax and generated declaration shapes are the alignment reference,
   including the goal of transplanting hand-written Dafny proof additions with mechanical
   renaming only.
5. A configured Swift module is resolved and verified as one Dafny program. Source files retain
   separate proof artifacts for ownership and hand-written additions, but are not separate
   namespaces or verification units.
6. Translation choices are proof inputs. They appear in generated headers and manifests, affect
   freshness hashes, and are never selected implicitly from the program being proved.

"Close to LemmaScript" does not mean copying a model that is wrong for Swift. Division,
remainder, equality, strings, wrapping arithmetic, and other genuine semantic differences still
need an exact encoding, an explicit verification profile, or a refusal.

## 2. What the examples reveal

The paired examples already contain the right comparison corpus. The integer-model, native-
indexing, native-append, and clause-shape slices removed much of the old checked machinery from
default output and aligned its structure; the remaining gap still makes the next work visible:

| Example | old checked baseline | current mathematical (2026-09-04) | LemmaScript `.dfy.gen` |
|---|---:|---:|---:|
| Clamp | 31 lines | 31 lines | 16 lines |
| IsSorted | 67 lines | 35 lines | 23 lines |
| LinearSearch | 75 lines | 34 lines | 25 lines |
| Maximum / maxElement | 70 lines | 38 lines | 23 lines |
| Parity / iff | 51 lines | 31 lines | 34 lines |

(The current column grew by a few lines since the integer-model work: every header now carries a
text-profile line, and multi-line `if/then/else` and clause spacing are the emitter's current
shape. The counts are a snapshot, not a gate; `wc -l examples/Proofs/LemmaSwiftExamples/*.dfy.gen`
is the source of truth.)

Default mathematical generation no longer emits `InInt64`, checked ordinary-arithmetic wrappers,
`SeqIndex`, `SeqExtensional`, or `SeqAppend`. It also keeps datatypes and callables in their shared
Swift source order, names method results `res`, and preserves direct return expressions. Phase 3
removed the isolated per-file Dafny modules: source-owned declarations now link at the top level of
one explicit-input project per configured Swift module.

`swiftChecked` still retains boundary clauses, arithmetic wrappers, and generated range
invariants. Indexing and append are native Dafny syntax; append's length-overflow check is an
explicit assertion immediately before the assignment.

Those costs are especially visible in array algorithms, which should be LemmaSwift's easiest
ports from LemmaScript.

## 3. LemmaScript alignment and porting target

Alignment has three layers. These are design and testing goals, not promises to preserve any
current LemmaSwift interface or generated text.

### 3.1 Annotation alignment

An annotation block copied from LemmaScript should work whenever its referenced program concepts
exist in Swift. LemmaSwift keeps Swift-friendly aliases, but it does not create a competing
specification language.

The shared target includes:

- `===` and `!==`, with `==` and `!=` retained as Swift-friendly aliases;
- `.length`, with `.count` retained as a Swift-friendly alias;
- `undefined`, with `nil` retained as a Swift-friendly alias;
- `\result`, `==>`, `<==>`, `forall`, and `exists` with the same precedence and associativity;
- typed quantifier binders such as `forall(k: nat, ...)`;
- `int` and `nat` verification types and LemmaScript-style `//@ type` refinements;
- declaration-leading annotations and body-prefix annotations as equally supported placements;
  body-prefix placement is supported directly; and
- matching meanings for shared directives such as `pure`, `extern`, `assert`, `assume`,
  `decreases`, and loop invariants.

Unsupported directives fail with a source-located diagnostic. Alignment is never implemented
by accepting and ignoring an annotation.

The specification grammar should have one shared conformance corpus with LemmaScript. A grammar
change is complete only when both parsers agree on syntax trees, precedence, aliases, and rejection
cases for the shared fragment.

### 3.2 Generated-Dafny alignment

For shared constructs, LemmaSwift follows LemmaScript's Dafny conventions:

- top-level `&&` in `requires`, `ensures`, and invariants is split into separate clauses;
- source declaration order is preserved;
- method results use `res`, freshened only when the source already owns that name;
- methods use `return expression` where possible;
- arrays are `seq<T>`, indexing is `s[i]`, and append is `s + [value]`;
- ordinary integer arithmetic is emitted as ordinary arithmetic in mathematical mode;
- shared helper definitions use the same name and contract when their semantics are the same;
- pure declarations use the same function and companion-lemma conventions; and
- identifier mangling is minimal and deterministic, adding qualification only for a real Swift
  overload or namespace collision.

Headers, source paths, unavoidable Swift qualification, and exact source control flow may differ.
The target is low-friction proof porting, not artificial byte identity between different programs
and not a stable pre-release ABI. The generated shape may be redesigned whenever a simpler or more
faithful translation is found.

### 3.3 Proof-port validation

Porting means more than copying annotations. A proof block from a LemmaScript `.dfy` should fit the
corresponding LemmaSwift `.dfy` after a documented mechanical mapping of source identifiers.

Paired fixtures must therefore test both generation and proof reuse. At least one loop proof, one
quantified array proof, one pure-function lemma, and one proof using a shared helper must be ported
and verified in CI. These fixtures measure porting friction; they do not freeze the output. When a
better translation changes the generated shape, update the mechanical mapping and fixtures rather
than retain an inferior form.

## 4. Integer models

The configuration is module-wide initially:

```toml
[[modules]]
name = "Core"
sourceRoot = "Sources/Core"
proofRoot = "Proofs/Core"
integerModel = "mathematical" # default
```

The supported values are `mathematical` and `swiftChecked`. Per-declaration overrides are deferred
until cross-model calls have a precise rule; silently composing functions proved under different
integer claims would be worse than requiring two modules.

### 4.1 Mathematical mode

This is the default and the LemmaScript-aligned profile.

- Swift `Int` lowers to Dafny `int`.
- `+`, `-`, `*`, and unary `-` lower directly.
- Parameters, results, sequence elements, sequence lengths, and mutable locals do not acquire
  generated `InInt64` clauses.
- Ordinary array append does not require an `Int.max` length precondition.
- Indexing remains checked because native Dafny indexing requires the index to be in range.
- Division by zero remains checked.
- Division and remainder still truncate toward zero, matching Swift rather than Dafny's Euclidean
  operators. A small shared helper is justified here because the native operator has different
  semantics.
- The `Int.min / -1` overflow case is not proved impossible in this mode; it belongs to
  `swiftChecked`.

A successful mathematical-mode check proves the functional contract of the mathematical
abstraction and the non-overflow traps still modeled by the translation. It does **not** prove
that the Swift execution cannot overflow. Correspondence with an actual Swift execution is
conditional on that execution not overflowing.

Every generated artifact and verification report states this limitation plainly, for example:

```text
Integer model: mathematical; Swift overflow safety not verified.
```

This is a verification profile, not an invisible axiom and not Swift wrapping arithmetic.

### 4.2 Swift-checked mode

This profile proves the stronger runtime claim: every supported trapping arithmetic operation is
safe for every input satisfying the author's contract.

The implemented baseline represents Swift integers as Dafny `int`, carries their bounds in
generated predicates, and routes executable trapping arithmetic through checked helpers. The
[Swift-checked design audit](DESIGN_SWIFT_CHECKED.md) found that this encoding catches
intermediate overflow, including in conditions and short-circuit expressions. It remains the
chosen encoding until case-study evidence justifies replacing it.

Subset types are a candidate, not a target commitment. Boundary subset types alone are
insufficient: `(value + 1) - 1` can have a representable final result after Swift would already
have trapped. A sound subset encoding must also introduce a bounded temporary at every executable
arithmetic node and preserve evaluation order. That extra normalization is accepted only if it
measurably improves proofs.

The profile must cover:

- addition, subtraction, multiplication, and unary negation;
- division and remainder, including zero and `Int.min / -1`;
- representability of array lengths after construction or append;
- loop-carried bounded values; and
- every integer reachable through a compound value.

`&+`, `&-`, and `&*` are different Swift operations. When admitted, they always receive wrapping
bit-vector semantics and are not controlled by `integerModel`.

### 4.3 Specifications stay mathematical

Contracts are not executed by Swift. Their arithmetic denotes mathematical arithmetic in both
profiles. For example:

```swift
//@ ensures \result.length == values.length + 1
```

must emit:

```dafny
ensures |res| == |values| + 1
```

It must never emit `AddInt64(|values|, 1)`. Overflow obligations arise from the Swift body, not
from the mathematical statement describing its result.

## 5. Native Dafny first

Helpers are warranted only when they supply semantics or facts Dafny does not already have.

### 5.1 Indexing

Dafny's native `s[i]` already requires `0 <= i < |s|`. It produces exactly the obligation needed
to prove that Swift subscripting does not trap. Therefore:

- emit `s[i]` directly;
- remove `SeqIndex`; and
- remove `SeqExtensional`, whose only purpose is to bridge `SeqIndex` back to native indexing.

### 5.2 Append

In both modes, `array.append(value)` uses native Dafny concatenation:

```dafny
array := array + [value];
```

Swift-checked mode additionally emits `assert InInt64(|array| + 1);` immediately before the
assignment. This keeps the new-length overflow obligation local while ensuring `SeqAppend` does
not enter contracts, executable terms, or subsequent proof steps.

### 5.3 Arithmetic

Mathematical-mode arithmetic is native Dafny arithmetic. Swift-checked arithmetic uses checked
helpers because native Dafny arithmetic does not create Swift's overflow obligation. This is a
justified semantic helper, unlike the removed indexing and append wrappers. A local-assertion or
typed-temporary encoding remains possible, but must preserve every intermediate and conditional
check and demonstrate a case-study benefit before replacing the helper baseline. Helpers remain
unconditionally necessary for genuinely different operations, including truncating
division/remainder and fixed-width bitwise behavior.

### 5.4 Target shape

The default translation of `Clamp.swift` should be structurally equivalent to:

```dafny
method clamp(value: int, lowerBound: int, upperBound: int) returns (res: int)
  requires lowerBound <= upperBound
  ensures lowerBound <= res
  ensures res <= upperBound
{
  var result := value;
  if result < lowerBound {
    result := lowerBound;
  }
  if result > upperBound {
    result := upperBound;
  }
  return result;
}
```

The default translation of append should contain the source operation, not a prelude API:

```dafny
method appending(value: int, values: seq<int>) returns (res: seq<int>)
  ensures |res| == |values| + 1
  ensures forall index :: 0 <= index < |values| ==> res[index] == values[index]
  ensures res[|values|] == value
{
  var result := values;
  result := result + [value];
  return result;
}
```

## 6. Pure declarations and calls

`//@ pure` should carry the LemmaScript meaning: the declaration is logically callable, not merely
free of externally visible mutation.

Generation follows this ladder:

1. A body already reducible to an expression becomes a Dafny `function`.
2. Straight-line local bindings and returning branches are converted to an expression where that
   preserves evaluation order.
3. An imperative pure body that cannot be converted becomes `function ... by method`, following
   LemmaScript's generated proof shape. The function's body is a generated delegation to a named
   `<name>_pure` slot function, emitted bodyless: the file parses while
   the definition is pending, everything else in the module verifies, and the by-method
   agreement and companion lemma are the located open obligations. The definition and its
   equivalence proof accumulate as additions in the hand-written `.dfy` — the slot's body below
   its declaration, invariants inside the by-method loop — and nothing generated is ever
   deleted.
4. A declaration not marked pure becomes a Dafny `method` when it uses statement form.

Pure-function postconditions follow LemmaScript's `<name>_ensures` companion-lemma convention so
lemma bodies have a familiar anchor when ported. If caller composition requires a postcondition
on the function declaration itself, the design must keep one authoritative contract and a clear
additions-only workflow; it must not create a second, inconsistent statement of the contract.

Calls are normalized into left-to-right temporary bindings when Dafny requires statement form.
Nested calls are not rejected merely because the backend needs to make Swift's evaluation order
explicit. Method-ness should not spread farther through the call graph than actual effects demand.

## 7. Module and artifact layout

One-source-at-a-time resolution is not a viable Swift model. Swift modules are multi-file, and
cross-file calls, overload resolution, datatypes, and recursive call groups must be known before
any file is emitted. The configured Swift module—not an individual source file and not the whole
workspace—is therefore the unit of compilation, Dafny linkage, and verification. Per-source proof
files remain an ownership and editing boundary only; they are not independent verification units.

The target pipeline is:

1. Parse every Swift source in the configured module once, then select verification roots from
   parsed annotations rather than text scans.
2. Treat every `//@ verify` declaration as a root and make all roots visible to one another in one
   module-wide symbol table. Admit `//@ extern` callables and struct shapes only when a root or an
   already reachable dependency references them. An unannotated or contract-only callee is never
   silently converted into an external assumption.
3. Build one module-wide semantic dependency graph, including mutually recursive groups.
4. Lower one module-wide Verification IR in which every declaration retains exactly one owning
   Swift source and its authored source order.
5. Decide generated names, declaration shapes, statement-form propagation, and support
   requirements globally, before partitioning any output.
6. Emit one `.dfy.gen` / `.dfy` proof pair per contributing owner source and one generated-only
   support `.dfy` for the configured module.
7. Write one `dfyconfig.toml` at that module's configured proof root with an explicit,
   deduplicated list of the support file and manual `.dfy` proof files.
8. Invoke Dafny once on that project so every declaration and every manual proof addition is
   resolved and verified as one program.

The following ownership rules are normative for Phase 3:

- Every generated user declaration has one owner and occurs in exactly one `.dfy.gen`; its
  additions-only `.dfy` contains the corresponding declaration exactly once in the verified
  program.
- Shared support declarations such as `Option`, `JSTruncDiv`, and `JSRem` occur only in the
  module's generated support artifact. A source proof references them but never copies them.
- Per-source declarations and shared support live at the Dafny top level. Source proof files do
  not wrap themselves in file-local modules and do not `include` or `import` one another.
- The project input list includes neither `.dfy.gen` baselines nor unrelated or stale `.dfy`
  files. A recursive `**/*.dfy` glob is not an acceptable substitute for the owned file list.
- Generated names are allocated against every user declaration, companion lemma, and support
  declaration in the module. A name that is unique within one source but collides elsewhere is
  resolved before any artifact is rendered.
- A per-source proof file is not promised to verify by itself. The supported verification command
  is the module's `dfyconfig.toml`, which loads every owned declaration exactly once.

Each configured Swift module receives its own Dafny project, even when several proof roots have a
common parent or are nested. One `lemmaswift check` invocation may verify all configured modules,
but it does so as separate Dafny programs; a broad project rooted at their common ancestor must not
merge their namespaces accidentally. Cross-configured-module calls and a Dafny import graph are
outside Phase 3 and fail with a source-located diagnostic rather than copying declarations or
inventing trust.

The shared support artifact contains only helpers required by its module. It is generated,
manifested, and never hand-edited. Changing its content or the selected integer model invalidates
every proof that depends on it.

Cross-file dependency hashes are computed from stable symbol IDs over executable calls,
specification calls, referenced verification types, and verified/trusted status. Mutually
recursive declarations are collapsed into canonical strongly connected components before the
component DAG is hashed; dependency hashing must not recurse naively through a cycle. A caller
becomes stale when a reachable callee's source, contract, model, or verification status changes.
Global emission inputs that are not dependency edges, including generated-name allocation and the
support plan, are recorded separately and invalidate every artifact whose generated bytes they can
change.

### 7.1 Executable linkage contract

Phase 3 starts with small projects checked by the pinned Dafny binary, not only string goldens.
The fixture matrix must demonstrate that:

- a caller and callee owned by different Swift files resolve and verify in one Dafny invocation;
- mutually recursive declarations split across files verify without a cyclic Dafny import graph;
- two source files requiring the same helper produce one support declaration and both verify;
- deliberately loading two definitions of the same declaration is rejected, pinning the failure
  the ownership rules prevent;
- `.dfy.gen` baselines and unrelated stale proofs are absent from the explicit project inputs; and
- two configured Swift modules may use the same Dafny-facing declaration names without collision
  because their projects are verified separately.

## 8. Roadmap

### Current implementation status

The integer-model, native-indexing, native-append, clause-shape, and source-order slices are
implemented in this repository:

- `integerModel` is module-wide, defaults to `mathematical`, and accepts `swiftChecked`;
- the selected model flows through Verification IR, generated headers, CLI reports, manifests,
  and freshness checks;
- mathematical mode omits integer and sequence-length range obligations, emits native ordinary
  arithmetic, and emits array append as sequence concatenation;
- `swiftChecked` retains checked boundary clauses and executable arithmetic helpers for now;
- specification arithmetic is mathematical in both profiles;
- mathematical `/` and `%` use LemmaScript-aligned `JSTruncDiv` and `JSRem` helpers;
- both profiles emit native Dafny `s[i]`, retaining Dafny's in-range proof obligation;
- both profiles emit native sequence concatenation, with an explicit new-length assertion in
  `swiftChecked`;
- top-level conjunctions in requires, ensures, invariants, and generated type obligations become
  ordered clauses, while nested conjunctions remain expressions;
- Typed and Verification IR carry one mixed declaration sequence, and Dafny emission preserves
  Swift declaration order across datatypes and callables (files remain path-ordered);
- statement-form methods name their result `res`, freshen it to `res'` when the method's source
  scope already uses `res`, and emit direct return expressions whenever Dafny permits them;
- configured Swift modules parse all source files together, retain every file as proof
  provenance, and resolve selected roots plus reachable trusted/type dependencies; unrelated app
  declarations do not enlarge the verification subset;
- the resulting module is lowered once, names and declaration shapes are allocated globally, and
  every emitted declaration has exactly one source owner;
- shared support is emitted once per configured module, whose exact proof inputs are listed in a
  project-local `dfyconfig.toml` and verified in one Dafny invocation;
- executable method calls nested in expressions are lifted to deterministic left-to-right
  temporaries while short-circuit and loop-condition evaluation order is preserved;
- SCC-collapsed dependency closures feed the manifest's hashes (schema 4 today — the canonical
  numbers are in [DESIGN.md §6](DESIGN.md)), while support, config, and complete module inputs
  are freshness-checked separately; and
- `SeqIndex`, `SeqExtensional`, and `SeqAppend` have been removed from generated output.

Phase 1 is implemented and its checked-in proof workspaces have been regenerated. Phase 0 is also
complete: it has an exhaustive, revision-pinned pair manifest and local LemmaScript
source/generated snapshots for every standalone example. Token-aware golden signatures compare
each pair directly, ignoring only the documented provenance, whitespace, and identifier
differences; no normalized file copies are stored. A zero-renaming port of
`distinct_seq_in_set_bound` from LemmaScript's `toposort.dfy` lives as an additions-only block in
the `IsSorted.dfy` workspace. Its upstream path and exact block digest are pinned in the comparison
manifest, and an end-to-end test checks both the digest and additions-only property before Dafny
verifies the workspace. This is the Phase 0 smoke port; ports that depend on corresponding
generated declarations still form the broader matrix required by §3.3 and Phases 2 and 5.

### Phase 0 — Establish the comparison baseline

- Pair every file in `LemmaSwift/examples` with its LemmaScript source and generated Dafny.
- Add normalized golden comparisons that ignore only documented header and identifier differences.
- Add at least one hand-written LemmaScript proof-addition port as an end-to-end fixture.
- Add `integerModel` to configuration, Verification IR, headers, reports, manifests, and freshness
  inputs before either model's output can be accepted as current.
- Record the exact proof claim for both profiles in tests and documentation.

Exit: the intended LemmaScript alignment and both proof claims are executable tests, not only
prose.

### Phase 1 — Make mathematical generation the default

- Make `mathematical` the default and introduce `swiftChecked` without preserving the current
  bounded output shape.
- Emit native arithmetic in mathematical mode.
- Emit native indexing and append in both modes.
- Remove `SeqIndex`, `SeqExtensional`, and `SeqAppend`.
- Ensure specification arithmetic bypasses executable overflow lowering.
- Split top-level contract and invariant conjunctions.
- Preserve source declaration order.
- Use LemmaScript-aligned result and return shapes.
- Regenerate the examples and verify every proof workspace.

Exit: Clamp, IsSorted, LinearSearch, and Maximum contain no generated prelude in mathematical mode,
and their declarations are structurally close to the corresponding LemmaScript output.

### Phase 2 — Complete shared annotations and generated shapes

- Add typed quantifier binders, `int`, `nat`, and `//@ type` refinements.
- Make body-prefix placement a permanent, tested input form.
- Run the shared specification-language conformance corpus.
- Align pure functions, companion lemmas, and `function by method` generation.
- Align shared helper names and contracts.
- Document the mechanical identifier mapping used by proof ports.

Exit: representative LemmaScript annotations paste without semantic edits, and the selected
hand-written proof additions verify after only the documented identifier mapping.

Phase 2 is implemented. Typed `int`/`nat` binders and declaration-wide `//@ type` refinements are
carried through every IR; leading and body-prefix annotations compose for declarations and loops;
and nested overlaps use LemmaScript's enclosing-body precedence. The shared parser corpus runs in
LemmaSwift and through the sibling-LemmaScript cross-check script. Explicit `pure` is preserved:
expression bodies emit functions, imperative bodies emit `function by method`, and authored
postconditions use fresh companion lemmas. Shared `Option`, `JSTruncDiv`, and `JSRem` definitions
are pinned exactly. The paired workspaces include the logical bodies and loop facts needed for the
new shapes and verify under Dafny; the larger proof-port matrix in §3.3 remains expansion work for
Phase 5.

### Phase 3 — Generate from the whole Swift module

- Pin the single-owner and whole-module linkage contract with Dafny 4.11.0 fixtures from §7.1.
- Resolve and lower selected roots and their dependencies together in one module-wide pipeline.
- Allocate names and declaration shapes globally, then emit per-source proof pairs from the
  module-wide IR without repeating declarations.
- Replace repeated file-local preludes with one generated support artifact per configured module.
- Generate one explicit-input `dfyconfig.toml` per configured module and verify that whole project
  in one Dafny invocation.
- Support cross-file calls and mutually dependent declarations.
- Normalize statement-form calls into ordered temporaries.
- Compute real SCC-aware transitive dependency hashes.

Exit: splitting a verified program across Swift files does not change what can be expressed or
proved; the module verifies as one Dafny program in which every declaration occurs exactly once;
and changing a callee invalidates every affected caller without invalidating unrelated modules.

Phase 3 is implemented. Executable Dafny 4.11.0 fixtures cover cross-file calls, cross-file mutual
recursion, single-owner shared support, duplicate-declaration rejection, explicit project inputs,
and independent configured-module namespaces. The CLI compiles complete configured modules,
writes one generated-only support artifact and one exact-input project per module, and verifies
each project once. The manifest (schema 4 today) records declaration ownership and SCC-aware
transitive dependency identities; freshness recomputes dependency, module-input, support, config,
integer-model, and text-profile hashes.
The checked-in example workspace has been migrated from file-local wrappers and verifies as one
module project while preserving its hand-written proof addition. The app-scale `Core` fixture also
pins reachability: its many unrelated unsupported declarations remain complete-module freshness
inputs without becoming semantic obligations. The case-study migrations further pin regeneration:
suffix additions are emitted once, additions follow a surviving specific line, unchanged empty
declaration proof slots survive unrelated header changes, and structurally ambiguous moves fail
closed. Equality also demonstrates the ownership rule in practice by reusing the single generated
`JSRem` support declaration instead of retaining a second certificate-local copy.

### Phase 4 — Validate and harden Swift-checked generation

The design gate is [DESIGN_SWIFT_CHECKED.md](DESIGN_SWIFT_CHECKED.md). Its audit retains the
current helper encoding and records the confirmed issues; Phase 4 does not begin with a wholesale
subset-type rewrite.

- Commit executable positive and negative Dafny fixtures for every admitted trapping operator and
  control-flow placement.
- Differentially test division, remainder, bitwise operations, and shifts against compiled Swift
  at boundary values.
- Represent recursive compound values with cycle-safe, source-owned validity predicates.
- Accept Swift's direct `Int.min` literal spelling.
- Accept `Int.min`, `Int.max`, `UInt8.min`, and `UInt8.max` as typed constant expressions in
  executable bodies and specifications.
- Make ordinary checked-helper contracts state bounded operands as well as bounded results.
- Preserve Swift source locations through Dafny overflow diagnostics. This usability item is
  deliberately deferred until case-study failures provide representative diagnostic shapes; it
  does not block the executable safety matrix or the ports.
- Measure proof size, verification time, and handwritten proof friction on the case studies before
  reconsidering subset types.

The core SWC-007 matrix is complete and executable. Its safe arithmetic, bitwise, control-flow,
append, subscript, closed-range, and nested-carrier fixtures verify with zero audit findings, while
the deliberate runtime traps are rejected. Division/remainder and bitwise/shift boundaries are
also compared with compiled Swift; excluded negative and oversized shift counts are pinned as
defined by Swift but rejected by LemmaSwift's narrower admitted domain. Recursive carriers use
least validity predicates and are verified for self recursion, mutual recursion across files,
nested array/optional wrappers, construction, projection, both integer profiles, and a zero-finding
audit. Ordinary checked helpers require bounded operands as well as fitting results, and checked
division/remainder wrap the same `JSTruncDiv`/`JSRem` value semantics used by specifications.

The case-study pass is also complete. Equality retains `swiftChecked` and verifies 1,540
obligations; EvenTab and Todo select `mathematical` and verify 2,244 and 2,959 obligations,
respectively, all with zero errors. Their additions-only proof surfaces measure 887 lines across
Equality's two artifacts, 338 lines for EvenTab, and 166 lines for Todo. The ports favor native
Dafny arithmetic and sequences in mathematical mode and provide no evidence that a subset-type
rewrite would reduce the checked proof burden enough to justify the larger encoding change.

SWC-004 source attribution remains explicitly deferred. It is the remaining user-facing Phase 4
polish item, not part of the semantic evidence gate: generated Dafny locations remain available,
and deferral does not change the verification claim.

Exit: the existing `swiftChecked` claim has a permanent executable evidence matrix; every admitted
value shape terminates compilation or fails with a source diagnostic; and any representation
change is supported by a measured case-study improvement rather than output aesthetics alone.

### Phase 5 — Expand ports, then the subset

Landed foundation, each with a written semantic rule and paired positive/negative tests:

- payload-bearing and payload-free enums plus exhaustive switches, from the Talk Timer port;
- integer raw-value enums, their projection, and their failable initializer, from the Rectangle
  case-study pass; String raw enums followed with the higher text APIs, under every text profile
  that models `==`;
- `Set` and `Dictionary` on Dafny's native collections with fixed scalar keys (`Bool`, `Int`,
  `UInt8`, `String` under `asciiNoCR`), containers of keys, and local synthesized-`Hashable`
  nominals — the Stage 0 and Stage 2 foundation of
  [DESIGN_SWIFT_HASHABLE.md](DESIGN_SWIFT_HASHABLE.md);
- the four text profiles and the first cut of the higher text APIs (interpolation, cluster APIs,
  String iteration) of [DESIGN_SWIFT_STRINGS.md](DESIGN_SWIFT_STRINGS.md);
- the `_pure` slot emission for imperative pure functions (LS-02).

Remaining expansion:

- Port increasingly proof-heavy LemmaScript examples before inventing Swift-only generator forms.
- Use those ports to drive ghost state, lemmas, set/dictionary iteration, and other shared
  constructs. Other raw types (`Character`, floating point, other integer widths) remain
  evidence-driven follow-ups.
- Keep the implemented declaration boundary in
  [DESIGN_GENERIC_FREE_FUNCTIONS.md](DESIGN_GENERIC_FREE_FUNCTIONS.md), then follow
  [DESIGN_SWIFT_GENERICS.md](DESIGN_SWIFT_GENERICS.md) for expansion: preserve compiler-selected
  identities, witnesses, and conversions rather than equating Swift constraints or subtyping with
  similarly spelled Dafny features.
- Follow [DESIGN_SWIFT_HASHABLE.md](DESIGN_SWIFT_HASHABLE.md) when expanding sets and maps beyond
  the landed key set: prove native Dafny equality matches Swift, or carry a verified custom
  equality witness instead of accepting the `Hashable` spelling alone.
- Add Swift-only features only with a written semantic rule and paired positive and negative tests.

Exit: new shared features remain close to the shared LemmaScript translation, and new Swift-only
features do not weaken either profile's proof claim.

## 9. Completion gates

A generation milestone is complete only when all applicable gates pass:

- Swift source examples compile.
- Toolchain unit and end-to-end tests pass.
- Generated golden files contain no unexplained drift.
- Both integer profiles verify for fixtures intended to support both.
- The additions-only rule still holds for every hand-written proof.
- Each configured module verifies through one explicit-input Dafny project; generated baselines,
  stale proofs, and proofs owned by other configured modules are not project inputs.
- Every emitted user or support declaration has exactly one owner and one occurrence in that
  project's verified inputs.
- Generated headers, manifests, and reports name the selected semantic profile.
- Freshness detects source, contract, dependency, tool, Dafny, support-prelude, and profile changes.
- No helper is emitted when native Dafny supplies the same semantics and obligation.
- The LemmaScript proof-port fixtures still verify.
- User-facing documentation describes the implementation that now exists.

### Documentation gate

`GEN.md` may describe future work. The README and reference documents must describe current
behavior. Every implementation change updates the affected documents in the same change:

| Change | Documents to review |
|---|---|
| proof claim or integer model | `README.md`, `Docs/SEMANTIC_TRANSLATION.md`, `Docs/SUBSET.md` |
| annotation or specification grammar | `Docs/ANNOTATIONS.md`, `Docs/SUBSET.md` |
| pipeline, IR, emitter, or artifact layout | `DESIGN.md`, `Docs/SEMANTIC_TRANSLATION.md` |
| roadmap status or sequencing | `GEN.md` |
| replacement of an older design commitment | `Docs/LEMMA_SWIFT_DAFNY_PLAN.md` and every document that links to it |

Examples and checked-in `.dfy.gen` files are documentation too. They are regenerated and reviewed
with the implementation rather than left showing the previous translation.

## 10. Guardrails and non-goals

- Mathematical mode is not marketed as proving Swift overflow safety.
- Swift-checked mode does not weaken an obligation merely to make a proof port easier.
- Specification arithmetic never changes meaning with the selected runtime integer model.
- Native Dafny indexing does not become unchecked merely because `SeqIndex` is removed.
- A Swift semantic mismatch is never hidden behind a familiar LemmaScript spelling.
- Unsupported syntax is refused, never dropped.
- Per-declaration integer profiles are not added until their call-composition rules are formalized.
- Phase 3 does not add cross-configured-module Dafny imports or combine configured modules into one
  Dafny namespace.
- Byte-for-byte output equality is not required where Swift source structure genuinely differs.
- No compatibility shims, legacy configuration readers, schema migrations, or dual generated
  formats are added for the current unreleased implementation.
- Existing `.dfy` proof additions may be regenerated or reworked when the new translation is
  materially better; the port fixtures guide the replacement but do not veto it.

The desired endpoint is simple: in mathematical mode, the proof should mostly look like the
algorithm. Selecting Swift-checked mode should add exactly the obligations needed to prove Swift's
stronger runtime behavior, without changing the mathematics of the contract.
