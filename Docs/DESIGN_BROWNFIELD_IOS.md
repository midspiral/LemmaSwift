# Design Decisions for Brownfield In-Place iOS Verification

> **Status:** Implemented (cross-cutting overview; detailed designs live in [DESIGN_SWIFT_CHECKED.md](DESIGN_SWIFT_CHECKED.md), [DESIGN_VALUE_SEMANTICS.md](DESIGN_VALUE_SEMANTICS.md), [DESIGN_WORKSPACE_AND_PROOFS.md](DESIGN_WORKSPACE_AND_PROOFS.md), [DESIGN_STUB_MODULES.md](DESIGN_STUB_MODULES.md), [DESIGN_OPAQUE_TYPES.md](DESIGN_OPAQUE_TYPES.md), and [DESIGN_THROWS.md](DESIGN_THROWS.md))  
> **Reference:** [SUBSET.md](SUBSET.md)  
> **Case study:** [`midspiral/Signal-iOS-lemmaswift`](https://github.com/midspiral/Signal-iOS-lemmaswift/tree/lemmaswift) ([`README_LemmaSwift.md`](https://github.com/midspiral/Signal-iOS-lemmaswift/blob/lemmaswift/README_LemmaSwift.md))  
> **Tests:** [`tools/test-verification.sh`](../tools/test-verification.sh), [`tools/test-workspace.sh`](../tools/test-workspace.sh), [`tools/test-opaque-types.sh`](../tools/test-opaque-types.sh), [`tools/test-untyped-throws.sh`](../tools/test-untyped-throws.sh), [`tools/test-soundness.sh`](../tools/test-soundness.sh), [`tools/test-conformance.sh`](../tools/test-conformance.sh)

This document summarizes the general Swift verification models and workspace design decisions implemented so existing production Swift code can be verified **in-place, comments-only** (without modifying executable Swift code, signatures, or imports).

Every feature follows three acceptability invariants:
1. **Zero app-specific logic in `LemmaSwift`**: only general Swift stdlib / Foundation / verification constructs.
2. **Sound and auditable**: faithfully models Swift trapping/slice semantics; zero silent axioms (`dafny audit` reports only explicit `//@ extern` or `//@ assume` boundaries).
3. **Tested positively and negatively**: every feature ships with both a verifying fixture and a counterexample/rejection test in `tools/test-verification.sh` or `tools/test-workspace.sh`.

---

## 1. `Foundation.Data` with Sound Slice `startIndex`
- **Model**: `datatype SwiftData = MakeSwiftData(bytes: seq<SwiftUInt8>, startIndex: int)` with invariant `|bytes| <= Int64Max && 0 <= startIndex && startIndex + |bytes| <= Int64Max` (and `0 <= startIndex` even under `mathematical` mode).
- **Equality**: `a == b` compares `a.bytes == b.bytes` (ignoring `startIndex`), matching Foundation `Data.==`.
- **Indexing & slicing**: `data[i]` asserts `data.startIndex <= i < data.startIndex + |data.bytes|` and accesses `data.bytes[i - data.startIndex]`. Slicing (`data[lo..<hi]`, `data[..<hi]`, `data.dropFirst(k)`) and `Data + Data` / `Data + [UInt8]` preserve or advance `startIndex`, while freshly constructed `Data` (`Data()`, `Data(count:)`, `Data([...])`, `[UInt8] + Data`) produce `startIndex == 0`.
- **Why**: Treating `Data` as a 0-based `seq<UInt8>` would be unsound for sliced `Data` values — a real source of iOS runtime crashes (`data-slice-index-bug.swift`). Modeling `startIndex` explicitly lets proofs both catch 0-index slice bugs and verify slice-safe codecs (like `Data.withoutPadding()`).

## 2. Fail-Closed `ArraySlice<T>`
- Array slices (`a[i...]`, `a[..<i]`, `a[lo..<hi]`, `a[lo...hi]`, `a[...]`, `dropFirst`/`prefix`/`suffix`) map to a distinct `.arraySlice(T)` type supporting `Array(slice)`, `Data(slice)`, `.count`/`.isEmpty`/`.first`/`.last`, concatenation, `Array.append(contentsOf:)`, and pure collection closures.
- Direct subscripting `slice[idx]` is rejected fail-closed so `LemmaSwift` never silently assumes `ArraySlice` is 0-indexed.

## 3. Zero-Axiom Pure-Arithmetic Bitwise & Shift Model
- Fixed-width integers (`UInt8`, `UInt16`, `UInt32`, `UInt64`, `Int32`, `Int64`, `UInt`) and `Int` support `&`, `|`, `^`, unary `~`, `<<`, `>>` (and compound assignments) with explicit shift-width/domain bounds checks (`0 <= shift < bitWidth` on unsigned; `0 <= shift < 63` and non-negative operands on signed `Int`/`Int64`, see [SEMANTICS.md §3](SEMANTICS.md#3-operational--trap-semantics-coretransformswift-coredafnyswift)).
- **Why pure arithmetic instead of Dafny `bvN` casts**: Experimentation showed Dafny's `bv16`/`bv32`/`bv64` <-> `int` (`bv2int`) bridge caused Z3 timeouts (30s+) on multi-byte shifts and masks. Replacing `bvN` casts with pure recursive arithmetic helpers (`Pow2`, `BitAndNat`, `BitOrBounded`, `BitXorBounded`, `BitShrNat`) yields exact bit semantics with **zero axioms** and verifies bit-packing codecs (Base32, ASN.1 DER length decoding, LEB128 varints) in 2–4 seconds.

## 4. Zero-Axiom `T.random(in:)` via Nondeterministic Choice
- `T.random(in: lo..<hi)` and `T.random(in: lo...hi)` emit a checked non-empty range assertion (`lo < hi` / `lo <= hi`) followed by Dafny's assign-such-that statement (`var r: T :| lo <= r < hi;`).
- This requires **zero `{:axiom}` declarations** and verifies postconditions universally over every possible runtime draw.

## 5. Runtime Traps (`assert`/`precondition`) & Rich Audited `//@ extern`
- `Swift.assert(cond, ...)` and `Swift.precondition(cond, ...)` lower directly to Dafny `assert cond;` (proving production assertions never trap). `fatalError` / `preconditionFailure` / `assertionFailure` lower to `assert false;` (proving unreachability).
- App-defined assertion and telemetry wrappers (e.g., `owsPrecondition`, `owsAssertDebug`, `owsFailDebug`, `owsFail -> Never`, `Logger.warn`, `String.isStructurallyValidE164`) use `//@ extern` with default arguments (`#fileID`, `#function`, `#line`), `@autoclosure` diagnostic parameters, `static func` owners, `Void`/`Never` return types, and `//@ extern` computed properties. Every `//@ extern` stays explicitly visible to `dafny audit`.
- **Soundness guard on ignored diagnostic arguments**: A compiler-checked allowlist (`validateIgnoredExternArgument` / `isSafeInterpolatedExpression` in `expressions-stdlib.swift` and `isSafeOmittedExternDefault` in `resolve.swift`, `SI-19`/`SI-34`) rejects trapping, mutating, or non-total expressions inside skipped diagnostic/interpolated arguments so an ignored argument can never hide a runtime trap.

## 6. Mutating Method Proofs (`\old(...)`, Guard Conditions, Typed Throws)
- `\old(expr)` is supported in `ensures` clauses and body invariants/assertions of `mutating` methods, evaluated against the pre-state `self_in` parameter.
- `mutating` methods may appear directly inside `if`/`guard` boolean conditions and `== nil`/`!= nil` checks (e.g., `guard read() != nil else { return false }`), and may use Swift 6 typed `throws(E)` (preserving `self` value mutations on both `Ok` and `Err` outcomes).

## 7. Initializers (`init`/`init?`), Raw-Value Enums, `fallthrough` & Stateless `class` Owners
- `//@ verify` on struct and enum `init` / `init?` lowers to Dafny factory methods supporting stored-property defaults, prelude bindings/assertions, branching / `guard let` field initialization, loops, `return nil`, `self = ...`, and `self.init(...)` / `.init(...)` delegation.
- Raw-value enums (`Int`, `UInt*`, `Int*`, `String`) support `.rawValue` and `EnumType(rawValue:)` via exhaustive match / single-evaluation chained conditionals (zero axioms).
- Exhaustive `switch` statements support `fallthrough` into non-binding cases.
- Stateless `static func` and stateless (`self`-free) instance methods on non-generic `class` owners, as well as nested value types (`struct`/`enum`) inside `class` and `extension Class`, are permitted without introducing heap/aliasing assumptions. Verified stateless instance methods require `private` (admitted even on stateful non-generic classes) or `final` on a fieldless class by default so subclass overrides cannot violate contracts; brownfield comments-only codebases may opt in on a fieldless non-`final` class with `//@ assume_final`, which preserves all statelessness checks and emits an explicit `lemma {:axiom} <name>_assume_final()` surfaced by `dafny audit`.

## 8. Brownfield Workspace Scoping & On-Demand Support Emission
- Multiple `[[modules]]` may share a `sourceRoot` when their explicit `sources` file sets are pairwise disjoint (enabling distinct `textProfile` or `-import-objc-header` settings for files in the same directory).
- `proofRoot` overlap is validated against each module's explicit `sources` and `compilationSources` rather than its parent `sourceRoot`, allowing brownfield repositories to keep `Proofs/` and `LemmaSwiftSupport/` cleanly outside Xcode app target directories.
- Optional `__LemmaSwiftSupport.dfy` helpers (`SwiftData`, `SwiftRange`/`SwiftClosedRange`, `SwiftCharacter`/`StringChars`, `SeqLastIndex`, `FixedInt`, `Pow2`/`Bit*`) are emitted **on demand** based on the module's IR, cutting baseline Dafny proof obligations roughly in half.
- Unreached sibling declarations in large Xcode files can be satisfied via `compilationSources` (typechecked by `swiftc`, never verified, emitting zero Dafny code and zero `dafny audit` axioms; verified code is mechanically prevented from calling helper functions declared only in `compilationSources`).

## 9. Custom Binary Operators (`<`, `-`, `+`, `^`), `Comparable`, `min`/`max`, and `//@ extern static let`
- Verified value types may declare `static func <`, `static func -`, `static func +`, and `static func ^` (custom `==`/`!=` remain rejected to preserve structural `Equatable` synthesis).
- Derived `Comparable` comparisons (`<=`, `>`, `>=`) and `Swift.min`/`Swift.max` (on modeled integers or verified `Comparable` value types) are verified via the SILGen witness-table oracle (`SI-33`) and lower via single-evaluation, left-to-right `.letIn` bindings matching Swift's exact tie-breaking semantics, with zero Dafny axioms.
- Structural `Equatable`/`Hashable` admission is governed by the whole-module `swiftc -emit-silgen` witness oracle ([DESIGN_STRUCTURAL_EQUALITY_GATE.md](DESIGN_STRUCTURAL_EQUALITY_GATE.md), `SI-01`/`EN-20`), which admits benign stdlib/user protocols and `@objc` raw-value integer enums while rejecting any protocol overriding `==` or `hash(into:)`.
- Stored `static let`/`static var` constants backed by unmodeled SDK macros (e.g., `kCCBlockSizeAES128`) may be annotated `//@ extern` (even inside nested `private` namespaces), staying explicitly visible to `dafny audit`; standard C SI time macros (`NSEC_PER_USEC`, `NSEC_PER_MSEC`, `NSEC_PER_SEC`, `USEC_PER_SEC`) are recognized by exact ClangImporter USR (`c:@macro@...`).
- Verified declarations may carry default parameter values (verified universally over all argument values, and verified call sites may omit defaulted arguments via `matchCallArguments`).

## 10. `stubModules` & Fail-Closed Compilation Isolation
- Production Xcode files frequently `import` third-party or sibling modules (e.g., `LibSignalClient`, `GRDB`) only for unverified declarations in the same file. Per-module `stubModules = ["ModuleName:relative/path/Stub.swift"]` compiles minimal Swift stub modules into a temporary `-I` directory and hashes stub sources in `proof-manifest.json` for freshness.
- **Fail-closed guardrails** ([DESIGN_STUB_MODULES.md](DESIGN_STUB_MODULES.md)): verified signatures, bodies, specifications, and modeled nominals may never reference symbols or types from a stub module (Rule 1), and stub modules may never extend modeled stdlib/Foundation types (Rule 3).

## 11. Built-In `Foundation.UUID` & Audited Opaque Types (`LS-B16`)
- `Foundation.UUID` is modeled on demand as `type SwiftUUID(==, !new)` with **zero `dafny audit` findings**, supporting value passing, struct/enum storage, `==`/`!=`, and `Set`/`Dictionary` keys.
- External domain types that verified code manipulates only abstractly (e.g., `Aci`, `IdentityKey`, `CGFloat`) may be annotated `//@ extern opaque`, `opaque(equatable)`, or `opaque(hashable)` ([DESIGN_OPAQUE_TYPES.md](DESIGN_OPAQUE_TYPES.md)). `LemmaSwift` synthesizes `swiftc` protocol-conformance probes, enforces zero structural leakage (no field reads, memberwise init, or `mutating` methods), and emits `type {:axiom} T(!new)` / `T(==, !new)` so every opaque assumption stays visible to `dafny audit`.

## 12. Constrained Extensions, Pattern Matching & Text/Collection Ergonomics (`LS-B18`, `LS-B20`)
- Constrained extensions (`where T == ConcreteType`, `where T: Equatable`/`Hashable`), specialized generic `typealias`es, tuple-pattern `switch (a, b)`, `if case`/`guard case`, unlabeled tail `break` in switch arms, `Set` relational predicates & `formUnion` (via zero-axiom `SeqToSet`), optional dictionary subscript removal (`d[k] = optV`), large distinct literal dictionaries via opaque balanced `MapFromSeq`, `FixedWidthInteger(bitPattern:)`, `T(truncatingIfNeeded:)`, `.bigEndian`, `compactMap`, `reduce`, `forEach`, `zip(a, b).map`, and non-capturing non-recursive local `func` helpers.
- Under `asciiNoCR`: function-local provenance-checked `String.Index` (`SwiftTextIndex(source, origin, offset)` with dynamic monotonic origins and `SwiftTextIndexEq`, `SI-09`/`SI-31`), `Substring` slicing, `uppercased()`, `lowercased()`, `dropLast(_:)`, `first`, `last`, lexicographic `<`/`<=`/`>`/`>=` (`AsciiLexLess` with zero-axiom strict total order lemma), and zero-axiom radix parsing `T(_:radix:)` (`2...36`).

## 13. Untyped `throws` (`any Error`) & `for-in` `\index`
- Untyped `throws` ([DESIGN_THROWS.md](DESIGN_THROWS.md)) lowers via an on-demand, zero-axiom `datatype SwiftAnyError = AnyError` (non-`Equatable`, non-`Hashable`), supporting typed→untyped widening on `try`, catch-all `do`/`catch` (rejecting downcast/pattern catches on untyped `do` fail-closed), throwing custom operators (`^`), and `//@ extern` non-failable `Error`-type initializers (verified by a `swiftc` `Error`-conformance probe and audited by `dafny audit`).
- Inside `for` loops (sequence `for x in seq`, ranges `lo..<hi`/`lo...hi`/`range.reversed()`, and `zip(...)`), `\index` exposes the zero-based iteration count in `//@ invariant`, `//@ assert`, `//@ assume`, and `//@ ghost` clauses.
