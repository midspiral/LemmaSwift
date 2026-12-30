# LemmaSwift Semantics & Trust Model

This document specifies the semantics LemmaSwift upholds and maps each mechanism to [`tools/src/Core/`](../tools/src/Core/), [`tools/src/Trust/`](../tools/src/Trust/), [`tools/src/Compiler/`](../tools/src/Compiler/), and [`tools/src/Frontend/`](../tools/src/Frontend/).

The architecture splits semantic responsibility into two parts:
- **`Core/` and `Trust/`** define and enforce the IR-to-Dafny semantics: value representations, builtin arity/evaluation/precondition obligations, pre-emission Core IR invariant validation (`validateVerificationFunctions`), checked-execution lowering, and the proof-addition/audit gate.
- **`Frontend/` and `Compiler/`** remain part of the trusted computing base for Swift-to-IR lowering (binding Swift syntax, overloads, implicit conversions, and receiver evaluation via `swiftc`, `sourcekitd`, and SILGen). Standard-library member recognizers lower through encapsulated operand-accounting combinators (`MatchedMemberCall`, `evalInOrder`, `emitBuiltin`, `withOrderedClosedRange`) so receivers and arguments are evaluated left-to-right even when a lowering discards, reorders, or reuses an operand value. For any verified Swift file, the emitted `.dfy.gen` serves as a **human-inspectable translation certificate**, and [`tools/test-conformance.sh`](../tools/test-conformance.sh) empirically cross-checks end-to-end Swift-to-Dafny correspondence against compiled Swift 6 execution.

---

## 1. The Formal Proof Claim

Suppose a Swift module passes `lemmaswift check` under configuration `(integerModel, textProfile)` and produces **0 unauthorized findings** under `dafny audit`.

### What Is Proved (Conditional Soundness & Trap Freedom)
For every selected `//@ verify` declaration `f` and every call to `f` whose runtime arguments satisfy:
1. `f`'s explicit `//@ requires` preconditions,
2. the representation validity invariants of `f`'s parameter types (§2), and
3. the active text-profile caller premise (`asciiNoCR` requires ASCII scalars excluding `\r`; `opaque` requires **no** caller premise),

assuming the explicit trust boundaries in §6 hold (64-bit little-endian Swift runtime, sound `swiftc`/`sourcekitd`/Dafny/Z3, no OOM/stack overflow, and any audited `//@ extern`/`//@ assume`/`//@ assume_final`/`stubModules`):

- **Termination:** Every modeled loop and recursive call in `f` terminates (checked by Dafny).
- **Trap Freedom (`swiftChecked`, default):** Every modeled Swift trap reachable on executed paths — integer overflow (`+`, `-`, `*`, unary `-`, `Int.min / -1`, `Int.min % -1`, checked conversions, `advanced(by:)`), division/remainder by zero, shift-width/bitwise-domain violations, out-of-bounds array/`Data`/`String.Index` indexing/slicing/mutations (`removeFirst`, `removeLast`, `remove(at:)`, `insert(_:at:)`, `swapAt`), invalid `Range` bounds (`lo > hi`), empty `T.random(in:)` ranges, invalid radix (`!(2 <= radix <= 36)`), negative `dropFirst`/`dropLast` (`String`)/`prefix`/`suffix`/`repeating`/`Data(count:)`, collection/string growth beyond `Int64Max`, forced `!` / IUO unwrap of `nil`, and Swift `assert`/`precondition`/`fatalError`/`preconditionFailure`/`assertionFailure` — is unreachable. Under opt-in `integerModel = "mathematical"`, `Int` maps to unbounded `ℤ` and correspondence is conditional on avoiding 64-bit `Int` overflow.
- **Value & Effect Equivalence:** Every terminating execution returns the modeled value (or `SwiftResult.Err` for `throws`/`throws(E)`), updates any `mutating` receiver purely as `(self_out, res)` (preserving receiver updates on both normal return and `throw`), and satisfies all `//@ ensures` postconditions and in-body `//@ assert`s.

### What Is *Not* Proved (Boundary Erasure)
- `//@` contracts are **erased at Swift runtime**. LemmaSwift inserts zero runtime checks into Swift. Unverified callers (UI, JSON `Codable` decoders, external modules) can violate `//@ requires` preconditions or construct invalid nominal values; see [ISSUES_FROM_STUDY.md](ISSUES_FROM_STUDY.md#2-the-safety-paradox-where-plain-swift-was-actively-safer-than-lemmaswift).
- Unselected files (`compilationSources`, UI adapters) are typechecked by `swiftc` for compiler context only and are not verified.

---

## 2. Value Domains & Representation Invariants (`Core/ir.swift`, `Core/builtins.swift`, `Core/dafny.swift`, `Core/dafny-support.swift`, `Core/text.swift`)

All built-in support models in `__LemmaSwiftSupport.dfy` are **constructive and axiom-free** (`0` `{:axiom}` declarations). Dafny itself verifies their consistency and postconditions.

| Swift Type | Dafny Representation | Representation Invariant / Validity Predicate | Source Anchor |
| --- | --- | --- | --- |
| `Bool` | `bool` | — | `Core/dafny.swift` |
| `Int` | `SwiftInt` (`swiftChecked`) / `int` (`mathematical`) | `[-2^63, 2^63 - 1]` (checked) | `Core/dafny-support.swift` |
| `UInt8`, `UInt16`, `UInt32`, `UInt64`, `Int32`, `Int64`, `UInt` | `SwiftUInt8`, `SwiftUInt16`, … | Exact signed/unsigned bit-width bounds (`[0, 2^w - 1]` or `[-2^(w-1), 2^(w-1)-1]`) | `Core/ir.swift`, `Core/dafny-support.swift` |
| `Foundation.Data` | `datatype SwiftData = MakeSwiftData(bytes: seq<SwiftUInt8>, startIndex: int)` | `\|bytes\| <= Int64Max && 0 <= startIndex && startIndex + \|bytes\| <= Int64Max`. Equality compares `bytes` only; `Set<Data>` / `Dictionary<Data, V>` normalize keys to `startIndex == 0`. | `Core/dafny.swift`, `Core/dafny-support.swift` |
| `Foundation.UUID` | `type SwiftUUID(==, !new)` (zero-axiom abstract value type) | Opaque equality & value semantics | `Core/dafny-support.swift` |
| `String` (`opaque`) | `datatype SwiftText = OpaqueText(canonical: string)` | Compile-time NFC normalization of literals; zero caller premise; only `==`, `!=`, `.isEmpty`, `Set`/`Dictionary`/`contains` admitted | `Core/text.swift` |
| `String` (`asciiNoCR`) | `type SwiftText = s: string \| IsASCIIWithoutCR(s) && \|s\| <= Int64Max` | Caller premise: ASCII scalars `< 128`, no `\r` (`13`), so scalars = graphemes and `.count` is additive | `Core/text.swift` |
| `String.Index` (`asciiNoCR`) | `datatype SwiftTextIndex = SwiftTextIndex(source: SwiftText, origin: int, offset: int)` | Indices stay local to a function. Direct comparisons require a shared positive origin and matching source text. Mutation gives the binding a fresh origin (`SI-09`, `SI-31`). | `Core/dafny-support.swift`, `Core/transform.swift` |
| `Character` (`asciiNoCR`) | `type SwiftCharacter = c: char \| c as int < 128 && c as int != 13 witness 'a'` | Single non-CR ASCII scalar | `Core/text.swift` |
| `[T]` / `Array<T>` | `SwiftArray<T>` (`checked`) / `seq<T>` (`mathematical`) | `\|s\| <= Int64Max` + recursive element validity | `Core/dafny.swift` |
| `ArraySlice<T>` | `SwiftArray<T>` / `seq<T>` (distinct `.arraySlice` IR type) | Direct indexing fails closed to prevent unsound 0-origin assumptions | `Core/ir.swift`, `Frontend/expressions.swift` |
| `Set<T>` / `Dictionary<K, V>` | `SwiftSet<T>` / `SwiftMap<K, V>` (`checked`); `set<T>` / `map<K, V>` (`mathematical`) | `\|c\| <= Int64Max` (checked); `Data` keys normalized to `startIndex == 0` and `Data` values inherit `SwiftData` validity; key/element types gated by SILGen `Hashable` oracle | `Core/dafny.swift`, `Frontend/types.swift` |
| `Range<T>` / `ClosedRange<T>` | `SwiftRange<T>` / `SwiftClosedRange<T>` | Constructed with `assert lo <= hi` (`Core/builtins.swift`); `validity(...)` currently returns `nil` (range parameters do not auto-assume `lo <= hi`) | `Core/dafny-support.swift`, `Core/builtins.swift` |
| Tuples `(A, B, ...)` | Dafny tuple `(A, B, ...)` | Recursive per-element validity | `Core/ir.swift`, `Core/dafny.swift` |
| `T?` | `datatype Option<+T> = None \| Some(value: T)` | Preserves nested `nil` vs `.some(nil)` distinction | `Core/dafny-support.swift` |
| `Result<T, E>` & `throws(E)` | `datatype SwiftResult<+T, +E> = Ok(value: T) \| Err(error: E)` | Covariant zero-axiom sum type | `Core/dafny-support.swift` |
| `any Error` (untyped `throws`) | `datatype SwiftAnyError = AnyError` | Non-`Equatable`, non-`Hashable`; downcast `catch` rejected fail-closed | `Core/dafny-support.swift` |
| Local `struct` / `enum` | Dafny `datatype` (one constructor per struct or enum case) | Pure value semantics; field validity propagates recursively (stopping at cyclic self-references — 1-level unfolding on recursive datatypes); synthesized `Equatable`/`Hashable`/`RawRepresentable` and derived `Comparable` gated by `swiftc -emit-silgen` | `Core/dafny.swift`, `Frontend/types.swift` |
| `//@ extern opaque(...)` | `type {:axiom} Name(!new)` or `Name(==, !new)` | Audited via `dafny audit`; conformance probed by `swiftc` | `Core/dafny-support.swift` |

---

## 3. Operational & Trap Semantics (`Core/transform.swift`, `Core/dafny.swift`)

1. **ANF Evaluation Order:** Every executable expression lowers through `DafnyLowering.expression` into explicit temporaries evaluated strictly left-to-right. Intermediate subexpressions carry range assertions (so `(Int.max + 1) - 1` is rejected even though the final mathematical value fits).
2. **Short-Circuit & Single Evaluation:**
   - `&&` and `||` guard RHS evaluation inside an `if` branch so RHS traps are checked only when reachable.
   - `??`, `?.`, `if let`, `guard let`, `while let`, and optional `switch` all share `.optionalMatch`, evaluating the optional scrutinee once.
   - Nested value-path updates (`arr[i].field = v`, `arr[i][k] = v`) evaluate each index step once (`Frontend/statements.swift:materializePath` + `Core/transform.swift:evaluatePathForRead`/`applyPathWrite`/`emitPathUpdate`) and functionally reconstruct the immutable root value.
3. **Arithmetic & Bitwise:**
   - `/` and `%` lower to `JSTruncDiv` (truncation toward zero) and `JSRem` (remainder carries dividend sign), asserting `rhs != 0` and `!(lhs == min && rhs == -1)` on signed types.
   - Bitwise `&`, `|`, `^`, `~`, `<<`, `>>` lower to constructive recursive arithmetic (`Pow2`, `BitAndNat`, `BitOrBounded`, `BitXorBounded`, `BitShrNat`):
     - On unsigned types (`UInt8`..`UInt64`, `UInt`), shifts assert `0 <= shift < bitWidth` and `~x` lowers to `max - x`.
     - On signed `Int` / `Int64`, bitwise `|`/`^` assert `0 <= lhs <= Int64Max && 0 <= rhs <= Int64Max`, `&` asserts `lhs >= 0 || rhs >= 0`, shifts assert `0 <= lhs <= Int64Max && 0 <= shift < 63` (and `<<` additionally asserts `lhs * Pow2(shift) <= Int64Max`), and `~x` lowers to `-x - 1`.
   - Unsigned string parsing (`ParseAsciiUnsigned`, `ParseAsciiRadixUnsigned`) matches Apple Swift `FixedWidthInteger.init?(_:radix:)`: `"-0"` / `"-00"` parses as `Some(0)`, while negative non-zero values return `None`.
4. **Collection Closures:** Pure `map`, `compactMap`, `filter`, `allSatisfy`, `contains(where:)`, `first(where:)`, `firstIndex(where:)`, `lastIndex(where:)`, `zip.map`, `Array.removeAll(where:)`, and `Dictionary.merging` lower their body through `DafnyLowering` inside a quantified ghost check block (`forall i | ... ensures true { ... }`) to enforce all runtime safety obligations before emitting the pure value expression; `reduce(_:_:)` and `forEach(_:)` lower as inline loops (`Frontend/statements.swift`).
5. **Mutations & Throwing Effects:**
   - A `mutating func` takes `self_in: Self` and returns `(self: Self, res: R)` (or `(self: Self)` for `Void`). `\old(expr)` in contracts reads `self_in`.
   - `mutating throws` returns `(self: Self, res: SwiftResult<R, E>)`, preserving receiver updates on both `Ok` and `Err`.
   - `throw` inside `do`/`catch` jumps to the enclosing labeled `do_block`; otherwise returns `Err(...)`. `try?` flattens nested optionals per SE-0230.
6. **`//@ pure` & `//@ opaque`:** Pure functions emit a Dafny `function ... by method { ... }` (with postconditions on companion `lemma <name>_ensures`, or a bodyless companion `function <name>_pure` slot when `derivedLogicalBody` cannot symbolically derive a body such as a loop). Dafny proves the logical expression matches the executable body. `//@ opaque` marks the Dafny function `{:opaque}` with `ensures` directly on the header (no `_ensures` lemma) and auto-inserts `reveal` inside `by method`.

---

## 4. Compiler & Witness Authority (`Compiler/`, `Frontend/nominals.swift`, `Frontend/types.swift`)

1. **Toolchain Pairing:** `SwiftCompiler.executable()` locates `swiftc` via `dladdr(sourcekitd_initialize)` so `swiftc` and in-process `sourcekitdInProc` come from the exact same Xcode toolchain.
2. **Unmodified First:** `swiftc -typecheck` runs on the unmodified original Swift sources before any specification helpers are synthesized.
3. **Compiler-Checked Contracts:** `spec.swift` and `resolve-specs.swift` splice `__lemma_*` Swift helper functions into the exact enclosing scope so `swiftc` + SourceKit check types, overloads, generics, `typealias`es, and `switch` exhaustiveness for every `//@` clause.
4. **SILGen Structural Witness Oracle:** Before admitting `==`, `Hashable`, or derived `Comparable` (`<=`, `>`, `>=`, `min`, `max`) on a local struct/enum, `NominalModels` runs `swiftc -emit-silgen -whole-module-optimization` on immutable copies of the unmodified module sources, verifies `sil_witness_table` thunks (`Equatable.==`, `Hashable.hash(into:)`, `hashValue`, `_rawHashValue`, `RawRepresentable.rawValue`, and `Comparable.<`/`<=`/`>=`/`>`), audits `function_ref` callees against exact stdlib symbols, and cross-checks SourceKit `isSynthesized`.

---

## 5. Proof Integrity & Audit Gate (`Trust/proof_additions.swift`, `Trust/workspace.swift`)

Review authored proof additions against the generated baseline. The structural
checks can miss edits that change which statements execute, which variables
they read, or what an axiom promises. Dafny verifies the merged program, so a
clean audit alone cannot establish that it still models the Swift source.
See [SI-35](ISSUES.md#si-35-proofadditions-structural-gate-bypasses-deferred-design-pass).

A configured `check` proceeds in four stages.

1. **Snapshot Pinning:** Hashes `lemmaswift.toml`, Swift sources, `compilationSources`, `stubModules`, `proofFiles`, explicit `dependencies`, and compiler dependency paths (`-I`, `-F`, `-Fsystem`, `-sdk` `SDKSettings`, `-resource-dir`, `-import-objc-header`, `-include`/`-imacros`, `-iframework`, `-isystem`/`-iquote`, `-ivfsoverlay`/`-vfsoverlay`, `-fmodule-map-file=`/`-fmodule-file=`, `-Xcc`) before and after verification.
2. **Additions-Only Structural Gate (`ProofAdditions`):** Checks that generated lines retain their order and tokens, screens additions for changes to contracts, control flow and bindings, and protects `__LemmaSwiftSupport.dfy` from edits.
3. **Staged Verify + `dafny audit` Reconciliation:** Runs `dafny verify` and `dafny audit` in a clean temp directory, reconciling every single `dafny audit` finding line-by-line against Swift-originated `{:axiom}` / `assume {:axiom}` lines. Any unexpected audit finding aborts the commit.
4. **Atomic Manifest Commit:** Writes `proof-manifest.json` (recording per-module `verified: Bool`) only after all checks pass.

---

## 6. Explicit Trust Boundaries & Grounding Oracle

### Trusted Computing Base (TCB)
- Apple `swiftc`, `sourcekitdInProc`, and Swift standard library on 64-bit little-endian macOS/iOS targets.
- Dafny 4.11 and Z3.
- The LemmaSwift translator (`tools/src/` — both the `Frontend/`/`Compiler/` Swift-to-IR surface and the `Core/`/`Trust/` IR-to-Dafny backend), mitigated by compiler/SourceKit/SILGen authority, human-readable `.dfy.gen` translation certificates, and the **independent differential conformance oracle** [`tools/test-conformance.sh`](../tools/test-conformance.sh) (`EN-17`, verifying exact value agreement, opaque Unicode NFC agreement, child-process `SIGTRAP` trap conformance, and anti-vacuity mutations).
- Explicit user-declared trust escapes surfaced by `dafny audit`: `//@ extern`, `//@ extern opaque(...)`, `//@ assume`, `//@ assume_final`, plus `stubModules` upstream fidelity and `asciiNoCR`/`mathematical` opt-in premises.
