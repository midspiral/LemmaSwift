# Semantics and Trust Model

LemmaSwift translates selected Swift declarations into Dafny and proves their contracts and runtime safety obligations. This document is the authoritative specification of what a passing verification run claims, how Swift values and operations map to Dafny, how proof integrity is enforced, and what sits inside the trusted computing base.

Semantic responsibility in [`tools/src/`](../tools/src/) splits cleanly across two boundaries (see [ARCHITECTURE.md](ARCHITECTURE.md#pipeline) for the end-to-end pipeline and [DESIGN.md](DESIGN.md) for subsystem design rationales):

- **[`Core/`](../tools/src/Core/) and [`Trust/`](../tools/src/Trust/)** enforce the IR-to-Dafny semantics: Dafny value domains, constructive zero-axiom support definitions, builtin arity/evaluation/precondition descriptors, pre-emission IR validation (`validateVerificationFunctions`), checked-execution lowering, and the proof-addition and `dafny audit` gates.
- **[`Compiler/`](../tools/src/Compiler/) and [`Frontend/`](../tools/src/Frontend/)** lower Swift source to verification IR using `swiftc`, in-process `sourcekitdInProc`, and whole-module SILGen witness inspection. Standard-library recognizers evaluate receivers and arguments strictly left-to-right even when lowering reorders, reuses, or discards an operand value. Every emitted `.dfy.gen` file serves as a human-inspectable translation baseline, and [`tools/test-conformance.sh`](../tools/test-conformance.sh) differentially cross-checks verified Dafny models against compiled Swift execution.

See [SUBSET.md](SUBSET.md) for the admitted Swift language subset and [ANNOTATIONS.md](ANNOTATIONS.md) for `//@` directive placement and specification syntax.

---

## The Proof Claim

Suppose a Swift file or configured module passes `lemmaswift check` under configuration `(integerModel, textProfile)`. Unlike `gen`, `regen`, or `check --emit-only` (which emit Dafny without proving it) and `freshness` (which compares recorded SHA-256 hashes without running Dafny), `check` runs both `dafny verify` and staged `dafny audit` reconciliation.

### What Is Proved

For every selected `//@ verify` declaration `f` and every call to `f` whose runtime arguments satisfy:

1. `f`'s explicit `//@ requires` preconditions,
2. the representation validity invariants of `f`'s parameter types ([Representation Invariants](#representation-invariants)), and
3. any active opt-in text-profile premise (`textProfile = "asciiNoCR"` requires ASCII scalars excluding `\r`; `textProfile = "opaque"` imposes **no** caller premise),

assuming the [Trusted Computing Base and Boundaries](#trusted-computing-base-and-boundaries) hold:

- **Termination:** Every modeled loop and recursive call in `f` terminates.
- **Trap Freedom (`swiftChecked`, default):** Every modeled Swift runtime trap on reachable execution paths is unreachable:
  - signed and unsigned integer overflow (`+`, `-`, `*`, unary `-`, signed `min / -1` and `min % -1`, checked integer conversions `T(_:)`, `advanced(by:)`),
  - division or remainder by zero,
  - shift-width and signed-bitwise domain violations,
  - out-of-bounds `Array`, `Foundation.Data`, and `String.Index` indexing, slicing, and in-place mutations (`insert(_:at:)`, `remove(at:)`, `removeFirst`, `removeLast`, `swapAt`),
  - invalid `Range` / `ClosedRange` bounds (`lo > hi`) and empty `T.random(in:)` ranges,
  - invalid integer-parsing radix (`!(2 <= radix <= 36)`),
  - negative `prefix`, `suffix`, `dropFirst`, `String.dropLast`, `Array(repeating:count:)`, or `Data(count:)` counts,
  - collection or string growth beyond `Int64.max` (`9223372036854775807`),
  - forced (`!`) or implicitly unwrapped `nil` optionals, and
  - Swift runtime failure assertions (`assert`, `precondition`, `fatalError`, `preconditionFailure`, `assertionFailure`).
- **Value and Effect Equivalence:** Every terminating execution produces the modeled return value (or `SwiftResult.Err` for `throws` / `throws(E)`), updates any `mutating` receiver purely as `(self_out, res)` (preserving receiver updates on both normal return and `throw`), and satisfies all `//@ ensures` postconditions and in-body `//@ assert` clauses.

### What Is Not Proved

- **Runtime boundary erasure:** `//@` contracts are comments erased at Swift runtime. LemmaSwift inserts zero runtime checks into compiled Swift code. Unverified Swift callers and external data boundaries (such as UI glue, FFI callbacks, or synthesized `Codable` decoders) are not checked by Dafny preconditions and can pass arguments that violate `//@ requires` or construct unverified nominal states unless validated at the boundary.
- **Unselected code:** Declarations without `//@ verify` and files listed only in `compilationSources` provide `swiftc` type context and are not verified.

---

## Verification Modes and Value Domains

Two orthogonal module settings in `lemmaswift.toml` control the executable integer and string domains (see [DESIGN.md](DESIGN.md#checked-integers-bitwise-operations-and-slices) and [DESIGN.md](DESIGN.md#strings-and-string-indices)).

### Integer Models

| Mode | Executable `Int` & Collections | Proof Guarantee |
| --- | --- | --- |
| `swiftChecked` *(default)* | `Int` maps to 64-bit `SwiftInt` (`[-2^63, 2^63 - 1]`); collections and `asciiNoCR` strings enforce `\|c\| <= Int64.max`. | Proves 64-bit signed integer overflow freedom and bounded collection growth alongside all other safety obligations. |
| `mathematical` *(opt-in)* | `Int` maps to unbounded Dafny `int`; collections map to unbounded `seq`/`set`/`map`. | Proves contracts and non-overflow safety obligations (nonzero divisors, index bounds, non-nil unwraps). Runtime equivalence is conditional on executions not overflowing 64-bit `Int`. |

Both single-file `gen`/`check` and configured modules without an `integerModel` entry default to `swiftChecked`. Fixed-width integer types (`UInt8`..`UInt64`, `Int32`, `Int64`, `UInt`) carry exact bit-width bounds in both modes, and arithmetic inside `//@` specifications is mathematical (`int`) in both modes.

For example, consider `safeIncrement` (from [`tools/fixtures/short-circuit.swift`](../tools/fixtures/short-circuit.swift)):

```swift
//@ verify
//@ requires value < 9223372036854775807
//@ ensures \result == value + 1
func safeIncrement(_ value: Int) -> Int {
  return value + 1
}
```

Under `swiftChecked`, executable addition emits a 64-bit range assertion while postcondition addition remains mathematical (schematic output with temporaries simplified):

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

### Text Profiles

| Profile | Domain & Caller Premise | Admitted `String` Operations |
| --- | --- | --- |
| `asciiNoCR` *(default)* | Non-CR ASCII scalars (`0 <= c < 128 && c != 13`) with UTF-8 length `<= Int64.max`. Travels as a caller premise on `String` inputs. | ASCII literals, `==`, `!=`, `<`/`<=`/`>`/`>=`, `.count`, `.isEmpty`, `+`, `.hasPrefix`, `.starts(with:)`, `.hasSuffix`, `.uppercased()`, `.lowercased()`, `.first`, `.last`, `.prefix`, `.dropFirst`, `.dropLast`, `Character`, function-local `String.Index`, `Substring`, `Array(string)`, `append`, ASCII radix parsing (`2...36`), pure closures, and `Set`/`Dictionary`/`Array` membership. |
| `opaque` | Arbitrary valid Swift Unicode strings modeled by canonical NFC scalar sequence (`OpaqueText`). **Zero caller premise.** | Any non-interpolated Unicode literal (NFC-normalized at translation time), `==`, `!=`, `.isEmpty`, `Set<String>`, `Dictionary<String, V>`, and `[String].contains`. Operations depending on grapheme or UTF-8 segmentation (`.count`, `+`, `.hasPrefix`, `.hasSuffix`, `Character`, `String.Index`) fail closed. |

---

## Representation Invariants

All built-in support definitions emitted into `__LemmaSwiftSupport.dfy` ([`Core/dafny-support.swift`](../tools/src/Core/dafny-support.swift), [`Core/text.swift`](../tools/src/Core/text.swift)) are constructive and contain **zero `{:axiom}` declarations**; Dafny verifies their consistency and helper lemmas directly.

| Swift Type | Dafny Representation | Representation Validity Invariant | Implementation |
| --- | --- | --- | --- |
| `Bool` | `bool` | — | [`Core/dafny.swift`](../tools/src/Core/dafny.swift) |
| `Int` | `SwiftInt` (`swiftChecked`) / `int` (`mathematical`) / `nat` (`//@ type ... nat`) | `-2^63 <= x <= 2^63 - 1` (`swiftChecked`); `0 <= x` (`nat`) | [`Core/dafny-support.swift`](../tools/src/Core/dafny-support.swift) |
| `UInt8`, `UInt16`, `UInt32`, `UInt64`, `Int32`, `Int64`, `UInt` | `SwiftUInt8`, `SwiftUInt16`, … | Exact unsigned `[0, 2^w - 1]` or signed `[-2^(w-1), 2^(w-1) - 1]` subset bounds | [`Core/ir.swift`](../tools/src/Core/ir.swift), [`Core/dafny-support.swift`](../tools/src/Core/dafny-support.swift) |
| `Foundation.Data` | `datatype SwiftData = MakeSwiftData(bytes: seq<SwiftUInt8>, startIndex: int)` | `\|bytes\| <= Int64Max && 0 <= startIndex && startIndex + \|bytes\| <= Int64Max` (`0 <= startIndex` in `mathematical`). `Data.==` compares `bytes` only; `Set<Data>` and `Dictionary<Data, V>` normalize keys to `startIndex == 0`. | [`Core/dafny.swift`](../tools/src/Core/dafny.swift), [`Core/dafny-support.swift`](../tools/src/Core/dafny-support.swift) |
| `Foundation.UUID` | `type SwiftUUID(==, !new)` | On-demand zero-axiom abstract value type with equality | [`Core/dafny-support.swift`](../tools/src/Core/dafny-support.swift) |
| `String` (`opaque`) | `datatype SwiftText = OpaqueText(canonical: string)` | Compile-time NFC normalization of literals; zero caller premise | [`Core/text.swift`](../tools/src/Core/text.swift) |
| `String` (`asciiNoCR`) | `type SwiftText = s: string \| IsASCIIWithoutCR(s) && \|s\| <= Int64Max` | Scalars `< 128` excluding `\r` (`13`), making scalars and graphemes 1-to-1 and `.count` additive | [`Core/text.swift`](../tools/src/Core/text.swift) |
| `String.Index` (`asciiNoCR`) | `datatype SwiftTextIndex = SwiftTextIndex(source: SwiftText, origin: int, offset: int)` | Strictly function-local; comparisons and slicing require matching `source` and shared positive `origin`; mutations allocate a fresh `origin` | [`Core/dafny-support.swift`](../tools/src/Core/dafny-support.swift), [`Core/transform.swift`](../tools/src/Core/transform.swift) |
| `Character` (`asciiNoCR`) | `type SwiftCharacter = c: char \| c as int < 128 && c as int != 13 witness 'a'` | Single non-CR ASCII scalar | [`Core/text.swift`](../tools/src/Core/text.swift) |
| `[T]` / `Array<T>` | `SwiftArray<T>` (`swiftChecked`) / `seq<T>` (`mathematical`) | `\|s\| <= Int64Max` (`swiftChecked`) plus recursive element validity | [`Core/dafny.swift`](../tools/src/Core/dafny.swift) |
| `ArraySlice<T>` | `SwiftArray<T>` / `seq<T>` (distinct `.arraySlice` IR type) | Same representation bounds as `[T]`; direct subscripting `slice[i]` is rejected so non-zero slice bases are never misindexed as 0-based | [`Core/ir.swift`](../tools/src/Core/ir.swift), [`Frontend/expressions.swift`](../tools/src/Frontend/expressions.swift) |
| `Set<T>` / `Dictionary<K, V>` | `SwiftSet<T>` / `SwiftMap<K, V>` (`swiftChecked`); `set<T>` / `map<K, V>` (`mathematical`) | `\|c\| <= Int64Max` (`swiftChecked`); `Data` keys normalized to `startIndex == 0` and `Data`-bearing dictionary values carry `SwiftData` validity; `Hashable` conformances verified via SILGen | [`Core/dafny.swift`](../tools/src/Core/dafny.swift), [`Frontend/types.swift`](../tools/src/Frontend/types.swift) |
| `Range<T>` / `ClosedRange<T>` | `SwiftRange<T>` / `SwiftClosedRange<T>` | Construction (`..<` / `...`) asserts `lo <= hi`; range parameters do not implicitly assume `lo <= hi` unless required in `//@ requires` | [`Core/builtins.swift`](../tools/src/Core/builtins.swift), [`Core/dafny-support.swift`](../tools/src/Core/dafny-support.swift) |
| Tuples `(A, B, ...)` | Dafny tuple `(A, B, ...)` | Recursive per-element validity | [`Core/ir.swift`](../tools/src/Core/ir.swift), [`Core/dafny.swift`](../tools/src/Core/dafny.swift) |
| `T?` / `Optional<T>` | `datatype Option<+T> = None \| Some(value: T)` | Preserves nested `None` vs `Some(None)` distinction; wraps element validity under `Some?` | [`Core/dafny-support.swift`](../tools/src/Core/dafny-support.swift) |
| `Result<T, E>` & `throws(E)` | `datatype SwiftResult<+T, +E> = Ok(value: T) \| Err(error: E)` | Covariant sum type; propagates validity for both `Ok` and `Err` payloads | [`Core/dafny-support.swift`](../tools/src/Core/dafny-support.swift) |
| `any Error` (untyped `throws`) | `datatype SwiftAnyError = AnyError` | Non-`Equatable`, non-`Hashable`; downcast and pattern `catch` clauses fail closed | [`Core/dafny-support.swift`](../tools/src/Core/dafny-support.swift) |
| Type parameter `T` | `T` (unconstrained) or `T(==)` (`Equatable` / `Hashable`) | Equality capability restricted to `Equatable` / `Hashable` constraints | [`Core/dafny.swift`](../tools/src/Core/dafny.swift) |
| Local `struct` / `enum` | Dafny `datatype` (one constructor per struct or enum case) | Pure finite value semantics; field/payload validity propagates recursively (unfolding one level across cyclic self-references); synthesized `Equatable`, `Hashable`, `RawRepresentable`, and derived `Comparable` verified via SILGen witness tables | [`Core/dafny.swift`](../tools/src/Core/dafny.swift), [`Frontend/types.swift`](../tools/src/Frontend/types.swift) |
| `//@ extern opaque(...)` | `type {:axiom} Name(!new)` or `type {:axiom} Name(==, !new)` | Uninterpreted value type with `swiftc`-probed conformances; surfaced by `dafny audit` | [`Core/dafny-support.swift`](../tools/src/Core/dafny-support.swift) |

---

## Operational Lowering Semantics

### Compiler Authority and Witness Verification

- **Paired toolchain ([`Compiler/sourcekit.swift`](../tools/src/Compiler/sourcekit.swift)):** `SwiftCompiler.executable()` locates `swiftc` via `dladdr(sourcekitd_initialize)` so `swiftc` and in-process `sourcekitdInProc` come from the identical toolchain. LemmaSwift typechecks unmodified Swift sources first and never falls back to syntactic name guessing when compiler USR or type facts are missing.
- **Compiler-typed contracts ([`Compiler/spec.swift`](../tools/src/Compiler/spec.swift), [`Compiler/resolve-specs.swift`](../tools/src/Compiler/resolve-specs.swift)):** Specification clauses are rewritten into shadow `__lemma_*` Swift helper functions in the exact enclosing lexical and generic scope so `swiftc` and SourceKit check types, overloads, `typealias`es, ghost bindings, and `switch` exhaustiveness.
- **SILGen structural witness oracle ([`Frontend/types.swift`](../tools/src/Frontend/types.swift)):** Before admitting `==`, `Hashable`, `RawRepresentable`, or derived `Comparable` (`<=`, `>`, `>=`, `min`, `max`) on a local struct or enum, LemmaSwift runs `swiftc -emit-silgen -whole-module-optimization` on unmodified module copies and inspects `sil_witness_table` thunks and `function_ref` callees to confirm that Swift's runtime operations match structural Dafny datatype equality and ordering.

### Evaluation Order, Branching, and Value Updates

- **Left-to-right ANF lowering ([`Core/transform.swift`](../tools/src/Core/transform.swift)):** Executable expressions lower through `DafnyLowering` into explicit temporaries in Swift's left-to-right evaluation order. Struct initializer arguments evaluate in source call order before being placed into datatype field order. Intermediate subexpressions carry their own `swiftChecked` range obligations (so `(Int.max + 1) - 1` fails as in Swift).
- **Short-circuiting and single evaluation:** `&&`, `||`, `?:`, `if` expressions, and `switch` guard branch evaluation so safety checks apply only on executed paths. Optional operations (`??`, `?.`, `?[]`, `if let`, `guard let`, `while let`, optional `switch`) share `.optionalMatch`, evaluating the optional scrutinee once. Forced `!` and compiler-inserted implicit unwraps generate proof obligations (`v.Some?`), never assumptions.
- **Pure value mutation and initializers ([`Frontend/statements.swift`](../tools/src/Frontend/statements.swift), [`Core/transform.swift`](../tools/src/Core/transform.swift)):** Local variable updates, collection mutations, and nested path writes (`arr[i].field = v`, `arr[i][k] = v`) evaluate each path index once (`materializePath` + `evaluatePathForRead` / `applyPathWrite`) and reconstruct the immutable root value. Verified `init` / `init?` / `init!` initializers enforce definite per-field initialization across stored defaults, guards, branches, and `self.init` delegation. A `mutating func` takes `self_in: Self` and returns `(self: Self, res: R)` (or `(self: Self)` for `Void`), binding `\old(expr)` to `self_in` and entry parameters.

### Arithmetic, Bitwise Operations, and String Parsing

- **Truncating division and remainder:** `/` and `%` lower to `JSTruncDiv` (truncation toward zero) and `JSRem` (remainder with dividend sign) rather than Dafny's Euclidean division, asserting `rhs != 0` and (on signed checked types) `!(lhs == min && rhs == -1)`.
- **Constructive bitwise and shift models ([`Core/transform.swift`](../tools/src/Core/transform.swift), [`Core/dafny-support.swift`](../tools/src/Core/dafny-support.swift)):** Bitwise `&`, `|`, `^`, `~`, `<<`, `>>` lower to recursive arithmetic helpers (`Pow2`, `BitAndNat`, `BitOrBounded`, `BitXorBounded`, `BitShrNat`):
  - On unsigned types (`UInt8`..`UInt64`, `UInt`), shifts assert `0 <= shift < bitWidth` and `~x` lowers to `max - x`.
  - On signed types (`Int`, `Int32`, `Int64`), `|` and `^` assert `0 <= lhs <= Int64.max && 0 <= rhs <= Int64.max`, `&` asserts `lhs >= 0 || rhs >= 0` (within 64-bit bounds), shifts assert `0 <= lhs <= Int64.max` with `0 <= shift < 63` on `Int`/`Int64` and `0 <= shift < 32` on `Int32` (with `<<` asserting `lhs * Pow2(shift) <= Int64.max` and checked lowering enforcing the destination signed type's bounds, including `[-2^31, 2^31 - 1]` on `Int32`), and `~x` lowers to `-x - 1`.
- **ASCII integer parsing:** `ParseAsciiSigned`, `ParseAsciiUnsigned`, and radix parsers (`ParseAsciiRadixSigned`, `ParseAsciiRadixUnsigned` for radices `2...36`) match Apple Swift `FixedWidthInteger.init?(_:radix:)`, including parsing `"-0"` as `Some(0)` on unsigned types while returning `None` for negative nonzero strings or out-of-range magnitudes.

### Loops, Closures, Throwing Functions, and Pure Functions

- **Loops:** `for` loops over ranges, sequences, and `zip` supply automatic termination. `while` loops lower to `while true { ... if !cond { break; } }` so side-effecting or checked loop conditions execute cleanly on every iteration, and therefore require an explicit `//@ decreases` clause.
- **Collection closures:** Pure inline combinators (`map`, `compactMap`, `filter`, `allSatisfy`, `contains(where:)`, `first(where:)`, `firstIndex(where:)`, `lastIndex(where:)`, `zip.map`, `Array.removeAll(where:)`, `Dictionary.merging`) check body safety inside a quantified ghost block (`forall i | ... ensures true { ... }`) before emitting pure sequence/map expressions. `reduce(_:_:)` and `forEach(_:)` lower as inline loops.
- **Error handling:** Typed `throws(E)` lowers to `SwiftResult<R, E>` and untyped `throws` lowers to `SwiftResult<R, SwiftAnyError>`. `mutating throws` returns `(self: Self, res: SwiftResult<R, E>)`, preserving receiver updates on both `Ok` and `Err`. `throw` inside `do`/`catch` jumps to the enclosing handler (supporting enum-case matching and automatic rethrow on typed `do`); `try` propagates `Err` (including typed-to-untyped widening); `try?` maps `Ok`/`Err` to `Some`/`None` with SE-0230 optional flattening.
- **`//@ pure` and `//@ opaque` ([`Core/dafny.swift`](../tools/src/Core/dafny.swift)):** `//@ pure` declarations emit a Dafny `function ... by method { ... }`, requiring Dafny to prove that the executable body equals the logical function. Transparent `//@ pure` functions place `//@ ensures` clauses on a companion `lemma <name>_ensures` (and emit a companion `function <name>_pure` slot when the body contains loops or imperative structure not directly derivable as one expression). Pairing `//@ pure` with `//@ opaque` emits `function {:opaque}` with `ensures` directly on the function header and `reveal <name>();` inside `by method`.

---

## Proof Integrity and Audit Gate

Configured workspaces manage generated baselines and authored Dafny proofs under `proofRoot` ([`Trust/proof_additions.swift`](../tools/src/Trust/proof_additions.swift), [`Trust/workspace.swift`](../tools/src/Trust/workspace.swift); see [DESIGN.md](DESIGN.md#workspaces-proof-merging-and-audit-reconciliation)):

- **Generated baselines vs. authored proofs:** LemmaSwift writes read-only `.dfy.gen` baselines alongside editable `.dfy` files (plus `__LemmaSwiftSupport.dfy`, `dfyconfig.toml`, optional standalone `proofFiles`, and `proof-manifest.json`). Declaration-anchored `ProofMerge` preserves authored lemmas, `_pure` bodies, and proof hints in `.dfy` across regenerations.
- **Code review of authored `.dfy` additions:** Authored additions in `.dfy` files and `proofFiles` should always be reviewed against their `.dfy.gen` baselines in code review alongside automated `ProofAdditions` and `dafny audit` checks. Because Dafny verifies the merged `.dfy` program, structural line and token screening is an automated guardrail rather than a semantic equivalence proof over arbitrary hand-edited Dafny statements.

Every configured `lemmaswift check` enforces four stages before updating workspace files:

1. **Snapshot Pinning:** Computes SHA-256 digests of `lemmaswift.toml`, selected Swift sources, `compilationSources`, `stubModules`, `proofFiles`, explicit `dependencies`, and compiler search/SDK paths (`-I`, `-F`, `-Fsystem`, `-sdk` `SDKSettings`, `-resource-dir`, `-import-objc-header`, `-include`/`-imacros`, `-iframework`, `-isystem`/`-iquote`, `-ivfsoverlay`/`-vfsoverlay`, `-fmodule-map-file=`/`-fmodule-file=`, `-Xcc`) before and after verification.
2. **Additions-Only Structural Gate (`ProofAdditions`):** Verifies that all `.dfy.gen` lines remain intact in order and token structure, screens authored `.dfy` insertions against altering generated contracts, control flow, or bindings, and forbids edits to `__LemmaSwiftSupport.dfy`.
3. **Staged `dafny verify` and `dafny audit` Reconciliation:** Runs `dafny verify` and `dafny audit` in a clean temporary staging directory, reconciling every `dafny audit` finding line-by-line against authorized Swift-originated `{:axiom}` or `assume {:axiom}` declarations in `.dfy.gen`. Any unexpected audit finding aborts verification with no files modified.
4. **Atomic Manifest Commit:** Commits merged `.dfy` / `.dfy.gen` artifacts and writes `proof-manifest.json` (recording `verified: true` per module) only after all gates succeed.

---

## Trusted Computing Base and Boundaries

A LemmaSwift proof rests on the following explicit components and boundaries:

- **Swift and Dafny toolchains:** Apple `swiftc`, in-process `sourcekitdInProc`, and the Swift standard library on 64-bit little-endian macOS/iOS targets; Dafny 4.11 and Z3; and execution within available memory and call-stack limits.
- **LemmaSwift translator ([`tools/src/`](../tools/src/)):** Both the `Compiler/` + `Frontend/` Swift-to-IR frontend and the `Core/` + `Trust/` IR-to-Dafny backend. Translation risk is mitigated by direct compiler/SourceKit/SILGen authority, zero-axiom `__LemmaSwiftSupport.dfy` definitions, inspectable `.dfy.gen` baselines, and [`tools/test-conformance.sh`](../tools/test-conformance.sh) (which tests exact value agreement, Unicode NFC agreement, child-process trap conformance, and anti-vacuity mutations against compiled Swift).
- **Runtime contract erasure:** `//@` annotations are comments erased at Swift runtime. Unverified Swift callers, UI code, Objective-C/C bridges, and decoders (such as synthesized `Codable`) are not gated by Dafny preconditions; untrusted inputs should pass through verified Swift initializers or validation functions before entering verified cores.
- **Reviewed proof additions:** Authored Dafny additions in `.dfy` files and `proofFiles` belong to the reviewed proof artifact and should be reviewed against `.dfy.gen` diffs in code review alongside `ProofAdditions` and `dafny audit`.
- **Explicit trust directives and module boundaries:**
  - `//@ assume`, `//@ extern`, `//@ extern opaque(...)`, and `//@ assume_final` emit explicit Dafny axioms surfaced by `dafny audit` (and matched 1-to-1 during `lemmaswift check`; run `dafny audit <proofRoot>/dfyconfig.toml` directly in CI to enforce a strict zero-findings policy).
  - `stubModules` isolate unreached external imports behind fail-closed checks (verified signatures, bodies, specs, and modeled nominals cannot reference stub symbols or types, and stubs cannot extend modeled stdlib/Foundation types), trusting that unverified peer compilation context matches upstream interfaces.
  - Opt-in domain premises: `textProfile = "asciiNoCR"` assumes reachable `String` inputs contain only non-CR ASCII scalars, and `integerModel = "mathematical"` omits 64-bit `Int` overflow obligations.
