# Design: Collection Closures, Total Expressions, and Higher-Order Iteration

> **Status:** Current Architecture & Extension Design  
> **Related Issues:** [`SI-05`](ISSUES.md#8-selected-resolved-soundness-issues), [`SI-12`](ISSUES.md#8-selected-resolved-soundness-issues), [`EN-08`](ISSUES.md#en-08-missing-fixed-width-integer-and-collection-stdlib-primitives), [`EN-13`](ISSUES.md#en-13-throwing-initializers-custom-subscripts-property-observers-and-higher-order-closures), [`EN-21`](ISSUES.md#summary-table-open-non-soundness-issues--enhancements)  
> **Implementation:** [`tools/src/Core/ir.swift`](../tools/src/Core/ir.swift), [`tools/src/Frontend/expressions-stdlib.swift`](../tools/src/Frontend/expressions-stdlib.swift), [`tools/src/Frontend/statements.swift`](../tools/src/Frontend/statements.swift), [`tools/src/Frontend/statements-switch.swift`](../tools/src/Frontend/statements-switch.swift), [`tools/src/Core/transform.swift`](../tools/src/Core/transform.swift), [`tools/src/Core/dafny.swift`](../tools/src/Core/dafny.swift), [`tools/src/Core/dafny-support.swift`](../tools/src/Core/dafny-support.swift)

---

## 1. Purpose

Swift codebases express most collection logic via standard-library higher-order operations (`allSatisfy`, `contains(where:)`, `map`, `compactMap`, `filter`, `first(where:)`, `firstIndex(where:)`, `lastIndex(where:)`, `removeAll(where:)`, `zip.map`, `Dictionary.merging`, `reduce`, and `forEach`). Because LemmaSwift intentionally does **not** model first-class function values (`FunctionTypeSyntax` has no `VerificationType` at [`types.swift:142-158`](../tools/src/Frontend/types.swift#L142-L158)), collection closures are lowered directly as specialized IR forms and loop constructs.

That lowering is surprisingly subtle: a closure body inside `xs.allSatisfy { $0 + 1 > $0 }` executes in Swift with full checked arithmetic and trapping semantics, yet lowers in Dafny to a pure logical quantifier or sequence comprehension (which must be total and side-effect-free). This document records the exact current two-tier architecture, its safety obligations (`SI-05`, `SI-12`, `EN-21`), its current limitations, and concrete alternatives for extending it (`reduce(into:)`, `enumerated()`, loop invariants on `reduce`/`forEach`, and `rethrows`/non-escaping closures).

---

## 2. Current Architecture: Two Lowering Tiers

LemmaSwift splits collection closures into two distinct tiers based on whether the operation produces a **pure logical value** or lowers to an **imperative Dafny loop**:

### 2.1 Tier 1 — Total Expression Closures (IR Expression Nodes)

Represented by three `VerificationExpression` cases (`ir.swift:428-435`) and `CollectionClosureOp` (`ir.swift:303-305`):
- `.collectionClosure(CollectionClosureOp, sequence:parameter:body:type:)`: `map`, `compactMap`, `filter`, `allSatisfy`, `containsWhere`, `firstWhere`, `firstIndexWhere`, `lastIndexWhere`.
- `.zipMap(lhs:rhs:leftParam:rightParam:body:type:)`: `Swift.zip(a, b).map { ... }` (`expressions-stdlib.swift:1094-1140`).
- `.dictionaryMerge(lhs:rhs:leftParam:rightParam:body:type:)`: `Dictionary.merging(_:uniquingKeysWith:)` (`expressions-stdlib.swift:1069-1090`).

Also desugared onto Tier 1:
- `Array.firstIndex(of:)` (`expressions-stdlib.swift:362-386`) → `.letIn` + `.collectionClosure(.firstIndexWhere, ...)`.
- `Array.removeAll(where:)` (`expressions-stdlib.swift:1226-1235`, `statements.swift:1633-1639`) → `.collectionClosure(.filter, ..., body: !pred)` + path update.

#### Receiver Support Matrix (`expressions-stdlib.swift:1165-1179`)

| Receiver | Element Type | Supported Tier 1 Ops | Notes |
| --- | --- | --- | --- |
| `Array<T>` | `T` | All 8 ops | Direct sequence |
| `ArraySlice<T>` | `T` | `map`, `compactMap`, `filter`, `allSatisfy`, `contains(where:)`, `first(where:)` | Excludes `firstIndex`/`lastIndex` because `.arrayFromSlice` currently erases `startIndex` (see [DESIGN_SLICES_AND_INDICES.md](DESIGN_SLICES_AND_INDICES.md)) |
| `String` / `Substring` | `Character` | `map`, `compactMap`, `filter`, `allSatisfy`, `contains(where:)` | Via `.textChars`; requires `asciiNoCR` profile |
| `Foundation.Data` | `UInt8` | `allSatisfy`, `contains(where:)`, `firstIndex(where:)`, `lastIndex(where:)` | `firstIndex`/`lastIndex` bind receiver once in `.letIn` and wrap with `.dataShiftOptionalIndex` (`dafny.swift:692-693`) so slice `startIndex` is preserved (`SI-12`) |

#### Frontend Validation (`expressions-stdlib.swift:978-1066, 1237-1310`)
- **`extractInlineClosure`** (`L978-996`): accepts either a single trailing closure or an inline closure argument; rejects `additionalTrailingClosures`.
- **`bindClosureParameters`** (`L998-1038`): supports named params (`x in`, `(x: T) in`) and shorthands (`$0`, `$1` via `expressions.swift:50-51, 280-285`); rejects capture lists (`[x]`), closure attributes, `throws`/`async`, and wildcard parameters (`_ in`).
- **`translateTotalClosure`** (`L1040-1066`):
  - Requires a single statement (`ReturnStmtSyntax`, bare `ExprSyntax`, or `ExpressionStmtSyntax`).
  - Translates with `inSpecification = true` (pure expressions only; outer `var`s may be read synchronously, never mutated).
  - Supports `SwitchExprSyntax` with `return <expr>` arms via `specificationSwitchExpression(..., allowReturnArms: true)` (`statements-switch.swift:58-81`, `EN-21`).
- **`requireTotalClosureBody`** (`L1269-1310`): recursively forbids operations that lack total Dafny expression lowering:
  - `/` and `%` (`L1271-1274`),
  - non-`//@ pure` calls (`L1275-1278`),
  - force-unwrap `.optionalValue` (`L1280-1282`),
  - dynamic `.textParseIntRadix` radices outside `2...36` (`L1283-1287`),
  - indexing/slicing/allocation builtins (`.index`, `.slice`, `.textIndexOffset`, `.dataIndex`, `.dataSlice*`, `.dataZeroFilled`, `.arrayRepeating`),
  - `.rangeMake` / `.closedRangeMake` *unless* `constantRangeOrdered(lo, hi)` proves `lo <= hi` statically (`L1237-1267`, `EN-21`),
  - `.tryPropagate` / `.tryOptional` (`L1304-1305`).

#### Quantified Ghost Safety Blocks (`SI-05`, `transform.swift:346-370, 620-663`)

Crucially, `requireTotalClosureBody` alone is **not** enough for soundness: checked `Int` addition (`$0 + 1`), fixed-width `UInt8` arithmetic, bitwise shifts, `MapAddUnique` dictionary literals (`[$0: 1, 0: 2]`), and `//@ pure` callee preconditions can still trap at runtime!

`lowerClosureExpression` (`transform.swift:620-663`) enforces these obligations in executable lowering:
1. Evaluates input collection(s) once in ANF left-to-right order (`L631`).
2. For `.dictionaryMerge` under `swiftChecked`, asserts `|(a).Keys + (b).Keys| <= Int.max` (`L366, L632`).
3. Lowers the closure body in a child `DafnyLowering` bound to the element variable(s) (`L633-645`).
4. If the child lowering emitted any assertions or checks (`!child.lines.isEmpty`), emits a quantified ghost proof block before the result expression (`L646-652`):
   ```dafny
   forall i: int {:nowarn} | 0 <= i < |xs| ensures true {
     var x := xs[i];
     var tmp := (x as int) + 1;
     assert -9223372036854775808 <= tmp <= 9223372036854775807;
   }
   ```
   (and symmetrically `0 <= zi < min(|a|, |b|)` for `.zipMap`, and `mk in a && mk in b` for `.dictionaryMerge`).
5. Emits the pure logical Dafny value (`forall`, `exists`, `seq(...)`, `SeqFilter`, `SeqCompactMap`, `SeqFirst`, `SeqFirstIndex`, `SeqLastIndex`, or map comprehension with `MapKeysUnionBound`).

For `//@ pure` functions containing Tier 1 closures, `derivedLogicalBody` (`dafny.swift:1071-1193`) emits the closed-form logical expression in the `function` header and `by method { ... }` with the quantified ghost safety checks in the body (`dafny.swift:1353-1380`).

### 2.2 Tier 2 — Imperative Loop Closures (`reduce` and `forEach`)

- **`Collection.reduce(_:_:)` (`statements.swift:1800-1923`)**:
  - Recognized ONLY in `let`/`var` initializers (`L147-150`), explicit `return` (`L236-238`), and implicit `return` (`L328-334`).
  - Supports `Range<Int>` (unrolled when `lo <= hi && hi - lo <= 16`, otherwise `.forRange`), `ClosedRange<Int>` (`.forRange`), and `Array<T>` / `String` / `Data` (`.forSequence`, snapshotting non-variable sequences).
  - Supports **full multi-statement Swift closure bodies** (including mutating captured outer `var`s and early `return` from a step via `.labeledBlock("reduce_step_<off>")`).
- **`Collection.forEach(_:)` (`statements.swift:1925-1952`)**:
  - Recognized in expression-statement position (`L374`) for `Array<T>` and `Data`; lowers to `.forSequence`.
- **Pure-function interaction**: because `.forRange`/`.forSequence`/`.labeledBlock` have no closed-form `derivedLogicalBody`, a `//@ pure` function using `reduce` or `forEach` falls back to an unimplemented `function F_pure(...)` slot (`dafny.swift:1352, 1381-1384`).

---

## 3. Pain Points & Soundness-Relevant Edge Cases

1. **Quantified ghost checks are conservative on short-circuiting ops (`allSatisfy`, `contains(where:)`, `first(where:)`, `firstIndex(where:)`):**
   - `forall i | 0 <= i < |xs|` requires the closure body to be trap-free for **every** element of `xs`, even elements *after* the first element that would have caused `allSatisfy` or `first(where:)` to stop early! This is sound (strictly stronger than Swift) and prevents subtle ordering bugs, but can cause false rejections on prefix-guarded predicates (e.g. `xs.firstIndex(where: { $0 == 0 || 10 / $0 > 1 })`).
2. **Short-circuiting vs. receiver evaluation on constant-body closures:**
   - `dafny.swift:454-464` folds constant-body `allSatisfy({ x in true })` to `true` and `contains(where: { x in false })` to `false`, which previously risked discarding trapping receivers (`m[999]`) until ANF evaluation of the receiver was enforced uniformly in `DafnyLowering` (`SI-06`, regression-locked in `test-soundness.sh` #25).
3. **`reduce` / `forEach` cannot carry `//@ invariant` annotations:**
   - `statements.swift:1856, 1877, 1912, 1920, 1951` hardcode `invariants: []`, so any non-trivial postcondition about a `reduce` accumulator fails unless the caller rewrites `reduce` into an explicit `for` or `while` loop (or the range is `<= 16` and gets unrolled).
4. **Missing common Swift idioms:**
   - `reduce(into:)` (rejected because `extractInlineClosure` forbids labeled leading args).
   - `xs.enumerated()` (in both `for (i, x) in xs.enumerated()` and `xs.enumerated().map { ... }`, `EN-08`).
   - Function/operator references (`xs.reduce(0, +)`, `xs.map(transform)`).
   - Wildcard closure parameters (`_ in true`), which are idiomatic Swift and tripped up even our own regression tests during `EN-16`.
   - `rethrows` and non-escaping higher-order helper functions (`DER.sequence`, `GraphAlgorithms.depthFirstSearch`, `EN-13`).

---

## 4. Design Alternatives for Extensions

### 4.1 Extending Tier 1 / Tier 2 Stdlib Operations

| Feature | Recommended Lowering | Alternative | Trade-offs |
| --- | --- | --- | --- |
| **Wildcard params (`_ in`)** | Generate a fresh unused `#closure-wild:<off>` binder in `bindClosureParameters` instead of rejecting `identifier == nil` | Keep rejecting `_ in` | Trivial (~5 LOC), zero soundness impact, matches idiomatic Swift |
| **`reduce(into:)`** | Lower alongside `reduce(_:_:)` in `statements.swift` by binding the `inout` accumulator directly to `targetID` (`statements.swift:1800`) | Require rewriting to `for` loop | ~40 LOC; unlocks a huge fraction of real Swift collection code (e.g. `Signal-iOS`, `swift-package-manager`) |
| **`xs.enumerated()`** | Model `.enumerated()` as a recognized wrapper in `for` loops (`(i, x)` binds index `i` and `xs[i]`) and in `collectionClosureExpression` (2-param closure `(i: Int, x: T)`) | Model `EnumeratedSequence<S>` as a general type | Wrapper recognition avoids polluting `VerificationType` with lazy sequence types while covering 95% of real usage |
| **Loop invariants on `reduce`/`forEach`** | Read leading `//@ invariant` annotations attached to the first statement inside the closure body (matching `while`/`for` in `annotations.swift`) and expose the accumulator variable in `SpecificationSource` | Require explicit `for`/`while` loops whenever invariants are needed | Clean and consistent with `for` loops, though requires a `ProofSites` entry for `reduce`/`forEach` closures |
| **Operator/function refs (`xs.reduce(0, +)`, `xs.map(f)`)** | Desugar compiler-bound `Swift` binary operators (`+`, `-`, `*`, `&`, `|`, `^`) and verified `//@ pure` free/static functions into synthetic 1- or 2-param closures at IR construction | Keep requiring inline `{ ... }` | Small, localized, compiler-checked; zero new IR nodes |

### 4.2 Higher-Order Non-Escaping / `rethrows` Functions (`EN-13`)

Three genuine architectural options exist if LemmaSwift later supports user-defined higher-order functions (e.g. `func withParser<T>(_ body: (inout Cursor) throws -> T) rethrows -> T`):

1. **Option A — Call-Site Monomorphization / Inlining (Recommended for non-escaping closures):**
   - For non-recursive `//@ verify` functions taking non-escaping closure parameters, specialize/inline the callee at each verified call site where a concrete inline closure is supplied (substituting the closure body at its call point inside the callee).
   - (+) Works with `throws`/`rethrows`, `mutating`/`inout` captures, and Dafny's first-order verifier with **zero** higher-order Dafny functions or heap frames.
   - (-) Cannot verify the higher-order helper modularly in isolation from its callers (each call site re-verifies the inlined body); does not cover escaping/stored closures.
2. **Option B — Pure Higher-Order Dafny Functions (`T -> U` with `requires`):**
   - Lower non-throwing, non-mutating closure parameters to Dafny function types `T --> U` with explicit precondition predicates (`f.requires(x)`).
   - (+) Truly modular verification of higher-order helpers.
   - (-) Cannot handle `throws`/`rethrows` or captured mutations cleanly; Dafny's SMT reasoning over higher-order function values is notoriously brittle compared to first-order specialization.
3. **Option C — Keep Higher-Order Helpers Outside the Subset (`//@ extern` + verified inner callbacks):**
   - Keep `FunctionTypeSyntax` unmodeled; require users to extract the inner loop/logic or mark wrapper helpers `//@ extern`.
   - (+) Zero frontend complexity; preserves fast, predictable first-order SMT proofs.
   - (-) Leaves `rethrows` parser combinators (`DER.sequence` in `swift-asn1`) unverifiable end-to-end.

---

## 5. Open Questions

1. Should we enable wildcard closure parameters (`_ in`) and `reduce(into:)` as small quick wins before considering `enumerated()` or `reduce` invariants?
2. For `allSatisfy` / `first(where:)` / `firstIndex(where:)`, is the current conservative all-elements `forall i | 0 <= i < |xs|` safety check the right permanent semantics, or should we ever model prefix-only safety (`forall j < i :: !pred(xs[j]) ==> safe(xs[i])`)?
3. For `EN-13` higher-order `rethrows` helpers (`swift-asn1`), is call-site specialization (Option A) acceptable given that it trades modular verification of the wrapper for first-order SMT reliability?
