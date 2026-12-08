# Catalogue of Known Issues & Enhancements

> **Last audited:** `main` at `17cfa96`, 2026-12-08 (`tools/src/` and release tooling; targeted follow-up)
>
> **Organization:** This document strictly separates **Part I: Soundness Issues (`SI-*`)** — cases where `swiftc` + LemmaSwift + Dafny accept a Swift program whose runtime behavior can trap or contradict the verified contract, or where an isolation guardrail can be bypassed — from **Part II: Non-Soundness Bugs & Enhancements (`EN-*`)** — fail-closed lowering bugs, false rejections, tooling/documentation defects, and testing or maintainability improvements.
>
> **Related:** [SUBSET.md](SUBSET.md), [SEMANTIC_TRANSLATION.md](SEMANTIC_TRANSLATION.md), [DESIGN_ARCHITECTURE.md](DESIGN_ARCHITECTURE.md)

Entries link to implementation or design evidence. Resolved soundness issues (with regression coverage in [`tools/test-soundness.sh`](../tools/test-soundness.sh)) are recorded in [§8](#8-selected-resolved-soundness-issues). Documented trust boundaries (intentional axioms and profile premises) are listed separately in [§7](#7-documented-trust-and-scope-assumptions).

**Release audit additions:** SI-24–SI-25 and EN-14–EN-18 below. Reproductions used a CLI freshly built from an immutable `0d31ae8` source snapshot, Apple Swift 6.4.2, and the configured default `swiftChecked` integer model. Both new soundness examples were checked with Dafny and compiled and executed as Swift; neither uses `extern` or `assume`. This is a targeted audit, not an exhaustive soundness claim.

**2026-12-08 follow-up:** Added SI-27 and EN-24, and reproduced SI-18's explicit-getter case, using a CLI freshly built from an immutable `17cfa96` snapshot, Apple Swift 6.4.2, Dafny 4.11.0, and `swiftChecked`. All 18 checks from `test-soundness.sh` cases 43–48 passed when their sources and expected diagnostics were run through configured workspaces with an explicit SDK and writable module cache. This is focused validation, not a full release-suite pass. SI-27 was reproduced with both `if` and `guard` early returns and compared with compiled Swift execution; neither example uses `extern` or `assume`.

**Release priorities:** Fix SI-27's initializer evaluation order and resolve the other remaining Part I items (SI-09, SI-18, SI-19). Add Swift/model comparison coverage (EN-17), then follow up with EN-18 to make builtin evaluation and representation obligations explicit. EN-24 is a smaller toolchain-discovery reliability fix. (EN-16 is resolved on `main`.)

---

# Part I: Soundness Issues (`SI-*`)

## Summary Table (Open Soundness Issues)

| ID | Severity | Area | Summary | Status |
| --- | --- | --- | --- | --- |
| [SI-09](#si-09-substring-stringindex-aliasing-on-equal-content-strings) | **Medium** | Strings / `String.Index` | `SwiftTextIndex` tracks source by string value (`s1 == s2`) rather than identity/offset, allowing cross-string or stale `Substring` index reuse | Open |
| [SI-18](#si-18-specification-dialect-and-nested-local-function-edge-cases) | **Low** | Specifications | `undefined` unconditionally rewrites to `nil`; `requires`/`ensures` annotations on nested local `func` ignored (`\old(localVar)` and local-func trailing `assert` fixed) | Open (partial) |
| [SI-19](#si-19-remaining-extern-ignored-argument-validation-gaps) | **Medium** | `//@ extern` | `IgnoredExternArgValidator` still permits `PostfixOperatorExprSyntax`, trapping `MemberAccessExprSyntax`, string interpolation, and trapping default args (`inout`, `//@ pure` dropped params, `as!`, prefix ops, dict literals, `..<`/`...`, and unmatched args fixed) | Open (partial) |
| [SI-27](#si-27-initializer-preludes-run-before-stored-property-defaults) | **High** | Initializers | Early `return nil` skips default-property evaluation in the model, although Swift evaluates those defaults before entering the non-delegating initializer body | Open |

---

## 1. Type System, Equality, Hashability, and Generics

*(All previously tracked type-system / equality / generic-constraint soundness issues — `SI-01`, `SI-02`, `SI-03`, `SI-04` — are resolved; see §8 below.)*

---

## 2. Arithmetic, Ranges, Strings, and Expression Lowering

### SI-09: `Substring` `String.Index` aliasing on equal-content strings
- **Severity:** Medium
- **Code:** [`tools/src/dafny-support.swift`](../tools/src/dafny-support.swift), [`tools/src/expressions.swift`](../tools/src/expressions.swift)
- **Cause:** `SwiftTextIndex` identifies its owning string by character content (`source: string`) rather than buffer identity/offset, so an index from a `Substring` (whose Swift offset is relative to the base `String`) can pass `idx.source == copy` against an equal-content `String` or reassigned `Substring`.

---

## 3. Annotations, Specifications, and Ghost State

### SI-18: Specification dialect and nested local function edge cases
- **Severity:** Low
- **Code:** [`tools/src/spec.swift:164-167`](../tools/src/spec.swift), [`AnnotationScanner`](../tools/src/annotations.swift#L175), [`registerLocalFunction`](../tools/src/statements.swift#L1733), [computed-getter lowering](../tools/src/resolve.swift#L246).
- **Cause:** (`\old(localVar)` and trailing `//@ assert` on local functions were fixed in `b47e27c`.) Remaining edge cases:
  1. `SpecificationRewriter` unconditionally rewrites any identifier named `undefined` to `nil` (and `===`/`!==` to `==`/`!=`), even when a real parameter/local is named `undefined`.
  2. Declaration-level annotations (`requires`/`ensures`/`decreases`) on nested local `func` declarations are consumed by `AnnotationScanner` and ignored by `registerLocalFunction`.
  3. Trailing `//@ assert` inside an explicit `get { ... }` is consumed by the annotation scanner but omitted by computed-getter lowering, which does not pass a trailing block to `statements`. Reproduced on `17cfa96`: a verified `Void` getter whose explicit `get` body contains `let x = 7` followed by a separate `//@ assert false` line reports `21 verified, 0 errors`. The shorthand getter form instead rejects the annotation as an orphan; it does not silently accept it. Add an explicit-getter regression that requires the false assertion to reach Dafny.

---

## 4. Trust Boundaries (`//@ extern`)

### SI-19: Remaining `extern` ignored-argument validation gaps
- **Severity:** Medium
- **Code:** [`tools/src/expressions-stdlib.swift:1187-1240`](../tools/src/expressions-stdlib.swift)
- **Cause:** Commit `b47e27c` rejected `inout` on `//@ extern`, `//@ extern //@ pure` with omitted/defaulted params, `//@ extern //@ pure -> Never`, `mutating //@ extern`, unmatched trailing args, and added `InOutExprSyntax`, `AsExprSyntax`, `DictionaryExprSyntax`, `PrefixOperatorExprSyntax`, and `..<`/`...` to `IgnoredExternArgValidator`. Still unchecked in ignored diagnostic arguments: `PostfixOperatorExprSyntax`, trapping `MemberAccessExprSyntax` computed properties, string interpolation (`CustomStringConvertible.description`), IUO coercions, and omitted trapping default arguments (`= fatalError()`).

---

## 5. Workspaces, Proof Merging, and Manifest Freshness

*(All previously tracked workspace soundness issues — `SI-22` and `SI-23` — are resolved; see §8 below.)*

---

## 6. Initializers and Evaluation Order

### SI-27: Initializer preludes run before stored-property defaults

- **Severity:** High
- **Code:** [prelude emission in `lowerInitializerBody`](../tools/src/resolve.swift#L955), [default evaluation in `lowerStoredFieldInit`](../tools/src/resolve.swift#L829).
- **Cause:** The initializer lowerer appends leading body statements to `output` before emitting stored-property defaults. A failable initializer's early return therefore makes the default's safety checks unreachable. Swift evaluates defaults before entering a non-delegating initializer body, including when the field will subsequently be overwritten. The earlier SI-15 fix preserves overwritten-default evaluation but does not place it before these preludes. The newly supported `if` prelude and the existing boolean `guard` path both exhibit the problem.
- **Reproduction:** The following verifies with `21 verified, 0 errors` on `17cfa96`, while compiled Swift traps with `Index out of range` when evaluating `Box(reject: true)`, which satisfies the precondition:

  ```swift
  struct Box {
    var value: Int = [Int]()[0]

    //@ verify
    //@ requires reject
    //@ ensures \result == nil
    init?(reject: Bool) {
      if reject { return nil }
      value = 1
    }
  }
  ```

- **Evidence:** Generated Dafny puts `return` before the empty-array bounds assertion. Replacing the `if` with `guard !reject else { return nil }` has the same verification/runtime mismatch. Replacing the default with `[7][0]` provides a passing verifier control.
- **Acceptance:** Determine whether initialization delegates before emitting body statements. For non-delegating initialization, evaluate each stored-property default once, in Swift's order, before any body prelude, retaining values needed for fields that are not overwritten. Preserve delegation semantics rather than evaluating defaults again in the caller. Add diagnostic-matched negative tests for both early-return forms, valid-default controls, and compiled-Swift comparisons, covering overwritten and retained defaults.

---

## 7. Documented Trust and Scope Assumptions

The following are **intentional, documented trust boundaries** rather than bugs (most are surfaced explicitly by `dafny audit` or stamped into generated headers):

- **`//@ extern` bodies and contracts** (`function {:axiom}` / `method {:axiom}` / `const {:axiom}`): trusted to match Swift behavior and visible to `dafny audit`.
- **`//@ assume` statements** (`assume {:axiom}`): trusted premises visible to `dafny audit`.
- **`//@ extern opaque(...)` types** (`type {:axiom} T(!new)` / `T(==, !new)`): trust value semantics / no shared mutable state on opaque classes, equivalence-relation `==`, and hash-consistent `Hashable` ([DESIGN_OPAQUE_TYPES.md](DESIGN_OPAQUE_TYPES.md)).
- **`stubModules` upstream fidelity:** assumes the real upstream module replaced by a stub does not add retroactive stdlib extensions that shadow modeled Swift/Foundation behavior ([DESIGN_STUB_MODULES.md](DESIGN_STUB_MODULES.md)).
- **`textProfile = "asciiNoCR"` caller premise:** unverified callers entering verified functions must pass ASCII strings without `\r` ([DESIGN_SWIFT_STRINGS.md](DESIGN_SWIFT_STRINGS.md)).
- **`integerModel = "mathematical"` opt-in unbounded-`Int` assumption:** `swiftChecked` is the default for both direct-file and configured workspaces and enforces 64-bit `Int` bounds (including on `Int(exactly:)`, `Int(str)`, `Int(str, radix:)`, and `Int(u)`). Explicitly configuring `integerModel = "mathematical"` deliberately models Swift `Int` as unbounded mathematical `int` (`ℤ`), omitting 64-bit overflow and range checks on `Int` operations and failable `Int` initializers.
- **Host/toolchain trust:** assumes a 64-bit little-endian Swift runtime matching the verified compiler target (`SwiftCompiler.validateIntegerTarget`, including `UInt16`/`UInt32`/`UInt64.bigEndian` modeled as byte swaps), no memory exhaustion/stack overflow, and sound `swiftc`/`sourcekitd`/Dafny/Z3 execution.

---

## 8. Selected Resolved Soundness Issues

Major soundness issues already fixed in `tools/src/` (retained here as regression guardrails; `b47e27c` fixes are regression-locked by [`tools/test-soundness.sh`](../tools/test-soundness.sh)):

| Commit | Issue Resolved |
| --- | --- |
| `main` (`SI-24`/`SI-25`) | **Resolved SI-24 & SI-25 (115 checks in [`tools/test-soundness.sh`](../tools/test-soundness.sh), checks 37a–38d):** Replaced `Data.insert(_:at:)`'s `.dataFromBytes` rewrite with a dedicated `startIndex`-preserving `.dataInsertByte` builtin ([`tools/src/ir.swift`](../tools/src/ir.swift), [`tools/src/statements.swift`](../tools/src/statements.swift), [`tools/src/transform.swift`](../tools/src/transform.swift), [`tools/src/dafny.swift`](../tools/src/dafny.swift)) with `startIndex <= idx <= startIndex + |bytes|` bounds and `swiftChecked` `endIndex` overflow checks; updated `runtimeAssertStatements` ([`tools/src/statements.swift`](../tools/src/statements.swift)) to eagerly lower explicit `line:` arguments as `UInt` before `.runtimeAssert`, accept only plain non-interpolated string literals for explicit `file:`, reject unknown/duplicate labels, and keep the lazy `@autoclosure () -> String` `message` distinct. |
| `fix/si01-structural-equality-gate` | **Resolved SI-01 & SI-03 (101 checks in [`tools/test-soundness.sh`](../tools/test-soundness.sh), design in [`DESIGN_STRUCTURAL_EQUALITY_GATE.md`](DESIGN_STRUCTURAL_EQUALITY_GATE.md)):** Upgraded `NominalCatalog` extension resolution in [`tools/src/nominals.swift`](../tools/src/nominals.swift) to resolve `typealias` and `#if`-wrapped extensions via SourceKit `indexsource` + `cursorinfo`, collected explicit witness declarations across all compilation sources, and added a lazy `swiftc -emit-silgen -whole-module-optimization` witness-table oracle ([`tools/src/sourcekit.swift`](../tools/src/sourcekit.swift), [`tools/src/types.swift`](../tools/src/types.swift), [`tools/src/resolve.swift`](../tools/src/resolve.swift)) running on immutable copies of the original module sources. The oracle validates `Equatable.==`, `Hashable.hash(into:)`, `Hashable.hashValue`, `Hashable._rawHashValue(seed:)`, and `RawRepresentable.rawValue!getter`, and audits `function_ref` callees inside synthesized `__derived_*_equals` / `hash(into:)` / `rawValue.getter` bodies (blocking local/imported protocol extensions, `typealias`/`#if` overrides, field-level free `==` hijacks, custom `_rawHashValue(seed:)`, custom enum `var rawValue`, and decoy `__derived_*`). Also split `equatableGenerics` vs `hashableGenerics` and verified `Swift.Equatable` (`s:SQ`) / `Swift.Hashable` (`s:SH`) USRs (`SI-03`). |
| `4d12891` | **Resolved SI-20 (78 checks in [`tools/test-soundness.sh`](../tools/test-soundness.sh)):** Upgraded `stubModules` Rule 3 in [`tools/src/resolve.swift`](../tools/src/resolve.swift) and [`tools/src/sourcekit.swift`](../tools/src/sourcekit.swift) from syntactic-only extension checking to compiler-backed semantic resolution via `CompilerSession` (`indexsource` `decl.extension.*` USRs + `cursorinfo` `typeUSR` for empty extensions), blocking direct, chained, nested, generic, protocol, Foundation (`Data`/`UUID`), conformance-only, empty, and cross-stub `typealias` extensions of modeled stdlib/Foundation types while still permitting unmodeled types (e.g. `Foundation.URL`) and stub-local types. |
| `2e40727` | **Resolved SI-22 (69 checks in [`tools/test-soundness.sh`](../tools/test-soundness.sh) + unit tests in [`tools/fixtures/workspace-contract-tests.swift`](../tools/fixtures/workspace-contract-tests.swift)):** Added [`tools/src/proof_additions.swift`](../tools/src/proof_additions.swift) (modeled on `LemmaScript/tools/src/dafny-proof-additions.ts` and hardened for LemmaSwift) with a full Dafny lexer, per-line token-identity checks on kept generated lines, rejection of bypass constructs (`assume`, `expect`, `decreases *`, `{:axiom}`, `@Axiom`, `{:verify ...}` != `true`, `{:only}`, `@VerifyOnly`, `{:extern}`, `{:termination ...}` != `true`, `include`), generated-header integrity (no added `requires`, clause extensions, or splits), bodyless authored-callable rejection, generated-body integrity (balanced added blocks, no `return`/`break`/`continue`, no bare assignments `:=`/`:|`, no shadowing of generated identifiers at generated block level, no expression tampering in generated function bodies), non-`\n` line-break rejection, `__LemmaSwiftSupport.dfy` immutability, standalone `proofFiles` validation, and `dafny audit` reconciliation in `verifyStagedModule` against Swift-emitted `{:axiom}`/`assume {:axiom}` lines. |
| `main` (closure checks) | **Resolved SI-05 (56 checks in [`tools/test-soundness.sh`](../tools/test-soundness.sh)):** Lowered `.collectionClosure`, `.zipMap`, and `.dictionaryMerge` bodies through `DafnyLowering.expression` inside quantified ghost check blocks (`forall ... ensures true { ... }`) in `transform.swift` before emitting the value expression, enforcing `swiftChecked`, fixed-width integer, bitwise, `MapAddUnique`, nested-closure, and short-circuit runtime safety checks while preserving `by method` equivalence. |
| `29531f7` | **Resolved SI-23:** Snapshotted standalone `proofFiles` in `planModule` against mid-verification TOCTOU edits; prevented partial-selection `check`/`regen` from advancing top-level `configurationHash` when unselected modules diverge from `lemmaswift.toml`; tracked `-resource-dir` and Clang `-Xcc` path flags (`-include`, `-imacros`, `-iframework`, `-isystem`, `-iquote`, `-ivfsoverlay`) in `dependencyURLs`; recorded per-module `verified: Bool` in `proof-manifest.json` so `regen`/`--emit-only` manifests are flagged stale by `freshness`. |
| `a317cdb` | **Resolved SI-12 (48 checks in [`tools/test-soundness.sh`](../tools/test-soundness.sh)):** Unified nested-path index materialization via shared `materializePath` in `statements.swift` (eliminating duplicate evaluation in nested dictionary subscript assignments `a[idx][k] = v`, nested collection mutations `a[idx].append`/`insert`/`remove`/`removeFirst`/`formUnion`/`removeValue`/`updateValue`, mutating RHS assignments, and compound assignments); bound `Data` receivers once in `Data.firstIndex(where:)`/`lastIndex(where:)`; evaluated receivers before arguments in `Collection.reduce` and `Data[range]`. |
| `5beb2ee` | **Resolved SI-06 & unified executable lowering (43 checks in [`tools/test-soundness.sh`](../tools/test-soundness.sh)):** Removed `execution: Bool` from `DafnyContext.expression` and deleted 11 unused checked-arithmetic helpers (`AddInt64`..`RemainderInt64`, `NegateInt64`, `AddUInt8`..`RemainderUInt8`) from `__LemmaSwiftSupport.dfy`; lowered `.matched` switch expressions unconditionally through shared `DafnyLowering.matched` and lowered all `while` conditions uniformly through `DafnyLowering` (`while true { ... if !test { break; } }`), letting Dafny enforce termination directly. |
| `fix/soundness-audit` | **Principled soundness fixes (regression-locked by [`tools/test-soundness.sh`](../tools/test-soundness.sh), 39 checks):** Rejected `Data` in composite `Equatable`/`Hashable` contexts and normalized `Set<Data>`/`Dictionary<Data, V>` keys with `startIndex == 0` invariants (SI-02); rejected colliding file-scoped `typealias` definitions (SI-04); hoisted `Array.firstIndex(of:)` sequence and target via `.letIn`; checked signed fixed-width `%` overflow, `.errorErase` argument evaluation, and constant-body closure receivers in `execution` mode; `BitShlInt` 64-bit upper bound; `ParseAsciiUnsigned`/`ParseAsciiRadixUnsigned` rejecting `"-0"`; `Swift.max` tie-breaking; `Data` `self.init(d)` `startIndex` reset; single-evaluation compound assignment and `tupleSwitchExpression`; closed-range subscript `lo <= hi` check; receiver evaluation on `ClosedRange.isEmpty` and nested `Array.reserveCapacity`; leading-zero integer dictionary key normalization; `do`/`catch` inside `switch` `break` target fix; SE-0230 `try?` flattening and nested-throw rejection; trailing/statement annotations in function/init/local-func bodies; ghost-alias shadowing and `\old(localVar)` rejection; overwritten default property initializer evaluation (SI-15); `//@ extern` `inout`/`mutating`/`//@ pure` dropped-param/`-> Never`/unmatched-arg rejections; `stubModules` Rule 1 canonical `opaque(equatable)` `==`, `.` masking, and direct sugar/protocol extensions; `final`/`private` requirement on verified stateless class methods (SI-21); `uninitializedLocals` branch/loop restoration; `ensures validity(selfOut)` on `Data`-containing `mutating` methods; `--allow-warnings=false` on single-file `verifyDafny`. |
| `7908630` | `Foundation.Data` slice `startIndex` soundness, `dropFirst`, `.letIn` scoping, and Dafny reserved keyword `opened` escaping. |
| `4576b09` | Restoring `localTypes` across `.branch` and `.matched` arms in `DafnyLowering`. |
| `dd825f2` | Skipping automatic loop validity invariants for uninitialized definite-init locals. |
| `eee7e21` | Recursive `SwiftData` and collection validity invariants inside `Optional`, `Result`, tuples, and `struct` fields. |
| `021055b` | Added `IgnoredExternArgValidator` to reject basic trapping/mutating ignored `//@ extern` arguments (remaining gaps tracked in [SI-19](#si-19-remaining-extern-ignored-argument-validation-gaps)). |
| `a2dff8b` | Added `stubModules` isolation Rules 1 & 3 and manifest hashing (the later SI-20 fix is recorded above under `4d12891`). |

---

# Part II: Non-Soundness Bugs, Friction, & Enhancements (`EN-*`)

> **Classification:** Part II contains fail-closed bugs, feature gaps, and code-quality work. Testing, documentation, and refactoring entries describe improvements rather than additional demonstrated soundness failures. Accepted-invalid-program cases belong in Part I.

## Summary Table (Open Non-Soundness Issues & Enhancements)

| ID | Category | Area | Summary | Motivating Case Study / Design Doc |
| --- | --- | --- | --- | --- |
| [EN-07](#en-07-ignored-diagnostic-reason-string-on-extern-error-factory-static-funcs) | **Small Enhancement** | `//@ extern` | `//@ extern` error `init` ignores uncontracted `reason: String`, whereas `//@ extern` `static func` error factories require modeling interpolated `reason:` strings | `swift-certificates` (`CertificateError.duplicateOID`/`unsupportedSignatureAlgorithm`), `swift-asn1` (`ASN1Error.invalidASN1Object`) |
| [EN-08](#en-08-missing-fixed-width-integer-and-collection-stdlib-primitives) | **Small Enhancement** | Stdlib Primitives | `bitWidth`, `leadingZeroBitCount`/`trailingZeroBitCount`, `quotientAndRemainder(dividingBy:)`, `Set(existingSet)`, `Array.enumerated()`, `String.firstIndex(of:)`/`lastIndex(of:)` (`T(truncatingIfNeeded:)`, `String.lowercased()`, `String.dropLast(_:)` resolved) | `swift-asn1`, `swift-certificates`, `swift-package-manager`, `wireguard-apple`, `bitwarden-ios` |
| [EN-10](#en-10-stdlib-and-external-modeled-type-extensions) | **Design Proposal** | Extensions | Generalizing `#ext:Foundation.Data` to concrete, constrained-generic (`extension Array where Element == UInt8`), unconstrained generic, and protocol extensions | [DESIGN_STDLIB_EXTENSIONS.md](DESIGN_STDLIB_EXTENSIONS.md) (`swift-asn1`, `swift-certificates`) |
| [EN-11](#en-11-custom-equatable-and-hashable-law-checking) | **Design Proposal** | Equality / Hashable | Verified custom `static func ==`, expression-pattern `switch`, lifted container equality, and automatic equivalence-relation law checking | [DESIGN_CUSTOM_EQUATABLE.md](DESIGN_CUSTOM_EQUATABLE.md) (`swift-http-types`, `swift-package-manager`, `wireguard-apple`) |
| [EN-12](#en-12-startindex-preserving-arrayslice-and-stringutf8view-byte-slices) | **Design Proposal** | Byte Slices | Sound `startIndex`-preserving `ArraySlice<T>` & `String.UTF8View` indexing, `popFirst()`, `prefix(while:)`, `firstIndex(where:)`, and range slicing (mirroring `SwiftData`) | `swift-asn1`, `swift-certificates`, `swift-http-structured-headers` (needs `DESIGN_ARRAY_SLICE.md`) |
| [EN-13](#en-13-throwing-initializers-custom-subscripts-property-observers-and-higher-order-closures) | **Design Proposal** | Language Core | `init(...) throws`, verified `subscript` getters/setters, `didSet`/`willSet` observers, `rethrows`/non-escaping closures, CoW storage, `Span`/byte buffers, `inout`, and mutable classes | [DESIGN_COW_STORAGE.md](DESIGN_COW_STORAGE.md), [DESIGN_SPAN_AND_BYTE_BUFFERS.md](DESIGN_SPAN_AND_BYTE_BUFFERS.md), [DESIGN_INOUT_AND_WRAPPING_ARITHMETIC.md](DESIGN_INOUT_AND_WRAPPING_ARITHMETIC.md), [DESIGN_MUTABLE_FINAL_CLASS.md](DESIGN_MUTABLE_FINAL_CLASS.md), [DESIGN_PROTOCOLS.md](DESIGN_PROTOCOLS.md) |
| [EN-17](#en-17-add-swiftmodel-conformance-tests-for-modeled-operations) | **Test Coverage** | Semantic models | Check supported operations against compiled Swift, including observable indices and eager argument evaluation | SI-24, SI-25 |
| [EN-18](#en-18-make-builtin-evaluation-and-representation-obligations-explicit) | **Maintainability** | Frontend / IR / backend | Make argument evaluation, safety checks, and representation invariants explicit when adding modeled operations | SI-24, SI-25; `BuiltinOp` lowering |
| [EN-24](#en-24-sdk-discovery-treats-stderr-warnings-as-part-of-the-sdk-path) | **Tooling Bug** | Toolchain discovery | Successful `xcrun` discovery can be rejected because stderr warnings are concatenated with its SDK path | Sandboxed macOS release checks |

*(Previously tracked `EN-01`–`EN-06` and `EN-09` were resolved in `feat/en01-en09-quick-wins`; `EN-14` was resolved in `7837dae`; `EN-15` was resolved in `92eb616`; `EN-19`, `EN-20`, and `EN-08`'s `T(truncatingIfNeeded:)` were resolved in `b3af91c`; `EN-21` was resolved in `47df070`; `SI-26` and `EN-22` were resolved in `17cfa96` (deferred `StringRepeat`/`StringReplaceAll`/`Data` Base64 work from `EN-23` remains off `main` on branch `wip/keepassium-broad-models`); `EN-16` is resolved on `main` — all 70 `expect_fail` cases and 27 `expect_fail_matching` cases in [`tools/test-soundness.sh`](../tools/test-soundness.sh) now use crash-checked `expect_dafny_fail`/`expect_cli_fail` helpers with exact diagnostics, 5 hidden broken fixtures were repaired, and 14 paired valid/explicit controls were added for 157 total checks.)*

---

## 9. Small, General Frontend & Stdlib Enhancements

*(Previously tracked `EN-01`–`EN-06` and `EN-09` have been resolved.)*

### EN-07: Ignored diagnostic `reason: String` on `extern` error factory `static func`s
- **Code:** [`tools/src/resolve.swift:402-432`](../tools/src/resolve.swift) vs. [`tools/src/resolve.swift:610-633`](../tools/src/resolve.swift)
- **Behavior:** `initializerSignature` ignores uncontracted `String` diagnostic parameters on `//@ extern` `Error` initializers (subject to `IgnoredExternArgValidator`), whereas `signature` treats `reason: String` on `//@ extern` error factory `static func`s (`CertificateError.duplicateOID(reason:)`, `ASN1Error.invalidASN1Object(reason:)`) as modeled `SwiftText`, rejecting interpolated diagnostic strings like `"duplicate \(oldExtension)"`.
- **Note:** Any extension here must coordinate with [SI-19](#si-19-remaining-extern-ignored-argument-validation-gaps) so interpolated expressions in ignored diagnostic arguments cannot trap or mutate state.

### EN-08: Missing fixed-width integer and collection stdlib primitives
- **Code:** [`tools/src/expressions-stdlib.swift`](../tools/src/expressions-stdlib.swift), [`tools/src/expressions.swift`](../tools/src/expressions.swift), [`tools/src/dafny.swift`](../tools/src/dafny.swift), [`tools/src/dafny-support.swift`](../tools/src/dafny-support.swift)
- **Candidates (each small and 1-to-1 with existing builtins):**
  - Fixed-width integers: `T.bitWidth` / `x.bitWidth`, `x.leadingZeroBitCount` / `x.trailingZeroBitCount`, `x.quotientAndRemainder(dividingBy:)`, and `Int8`/`Int16` fixed-width kinds (`T(truncatingIfNeeded:)` resolved).
  - Collections & Strings: `Set<T>(existingSet)` identity constructor (`wireguard-apple`), `Array.enumerated()` (`swift-package-manager`, `bitwarden-ios`), `String.firstIndex(of:)` / `lastIndex(of:)` (`String.lowercased()` and `String.dropLast(_:)` resolved).

---

## 10. Architectural Enhancements (Require Design Review)

These capabilities cross major semantic or architectural boundaries and should be implemented only from reviewed `DESIGN_*.md` specifications:

### EN-10: Stdlib and external modeled-type extensions
- **Design Doc:** [DESIGN_STDLIB_EXTENSIONS.md](DESIGN_STDLIB_EXTENSIONS.md)
- **Scope:** Compiler-backed canonical owner resolution for concrete stdlib value extensions (`extension Int`, `extension UInt`, `extension UInt8`), constrained generic extensions (`extension Array where Element == UInt8`, `extension [UInt8]`), unconstrained generic container extensions (`extension Array`), and monomorphized protocol extensions (`extension FixedWidthInteger`).

### EN-11: Custom `Equatable` and `Hashable` law checking
- **Design Doc:** [DESIGN_CUSTOM_EQUATABLE.md](DESIGN_CUSTOM_EQUATABLE.md)
- **Scope:** Verified custom `static func ==`, expression-pattern `switch`, lifted container equality (`SwiftEq_<Composite>`), and automatic reflexivity/symmetry/transitivity/`Hashable` compatibility lemmas (directly catches production bugs like `HTTPFields.==` in `swift-http-types` and `VersionSetSpecifier.==` in `swift-package-manager`).

### EN-12: `startIndex`-preserving `ArraySlice` and `String.UTF8View` byte slices
- **Design Doc:** Pending (`DESIGN_ARRAY_SLICE.md`)
- **Scope:** Sound `(bytes: seq<T>, startIndex: int)` model mirroring `SwiftData`, supporting `startIndex`, `endIndex`, `index(after:)`, `popFirst()`, `prefix(while:)`, `firstIndex(where:)`, bounds-checked `slice[i]` and `slice[lo..<hi]`, and `String.UTF8View` bridging — unlocks binary/wire codecs and `ASN1NodeCollection.Iterator.next()` / `isOrderedAccordingToSetOfSemantics()` in `swift-asn1`, `swift-certificates` (`IPConstraints`, `DNSNames`, `ServerIdentityPolicy`), and `swift-http-structured-headers`.

### EN-13: Throwing initializers, custom subscripts, property observers, and higher-order closures
- **Related Design Docs:** [DESIGN_COW_STORAGE.md](DESIGN_COW_STORAGE.md), [DESIGN_SPAN_AND_BYTE_BUFFERS.md](DESIGN_SPAN_AND_BYTE_BUFFERS.md), [DESIGN_INOUT_AND_WRAPPING_ARITHMETIC.md](DESIGN_INOUT_AND_WRAPPING_ARITHMETIC.md), [DESIGN_MUTABLE_FINAL_CLASS.md](DESIGN_MUTABLE_FINAL_CLASS.md), [DESIGN_PROTOCOLS.md](DESIGN_PROTOCOLS.md), [DESIGN_THROWS.md](DESIGN_THROWS.md)
- **Additional design docs still to draft as needed:**
  - Throwing initializers (`init(...) throws`, ubiquitous across `DERParseable`/`BERParseable` and `UTCTime`/`BasicConstraintsValue`).
  - Verified custom `subscript` getters and setters (`AdjacencyMatrix`, `OrderedMap`, `Certificate.Extensions[oid:]`).
  - Property observers (`didSet`/`willSet`, including Swift's `init`-skips-`didSet` semantics).
  - Non-escaping / `rethrows` closure parameters (`DER.sequence`, `WarningControlFlags.splitSwiftWarningControlFlags`, `GraphAlgorithms.depthFirstSearch`).
  - Floating-point / `Date` / `TimeInterval` modeling (`GeneralizedTime`, `TOTPGenerator`, `ExpiryPolicy`).

---

## 11. Release Tooling, Tests, and Code Quality

### EN-17: Add Swift/model conformance tests for modeled operations

- **Code:** [`test-soundness.sh`](../tools/test-soundness.sh), [`dataMutationCall`, `statements.swift:1463`](../tools/src/statements.swift#L1463), [`dataBuiltin`, `dafny.swift:641`](../tools/src/dafny.swift#L641), [`emitBuiltinPreconditions`, `transform.swift:462`](../tools/src/transform.swift#L462).
- **Motivation:** Proving generated Dafny establishes properties of the emitted model. SI-25 demonstrates that the model itself can have the wrong result; SI-24 and SI-27 demonstrate missing or reordered evaluation. The relevant soundness fixtures, including the new initializer checks in case 48, invoke the verifier without also executing their Swift behavior.
- **Scope:** Add a small deterministic suite that compiles and runs ordinary Swift examples and checks that LemmaSwift accepts their true contracts and rejects deliberately false ones. Start with `Data` operations on slices and zero-origin values, integer boundaries, argument and initializer-default evaluation, and throwing/mutating calls. For `Data`, compare bytes and indices, not just counts. Run expected traps in a child process and distinguish the intended trap from compilation or launch failure.
- **Acceptance:** The suite detects SI-24, SI-25, and SI-27 on their affected revisions, passes their corrected implementations, and runs in the existing CI gate using the supported Swift/Dafny versions. Record tool versions with failures. This supplements proof tests; finite runtime examples are not a soundness proof.

### EN-18: Make builtin evaluation and representation obligations explicit

- **Code:** [`BuiltinOp`, `ir.swift:158`](../tools/src/ir.swift#L158), [`VerificationExpression.builtin`, `ir.swift:431`](../tools/src/ir.swift#L431), [`runtimeAssertStatement`, `statements.swift:1196`](../tools/src/statements.swift#L1196), [`builtinExpression` / `emitBuiltinPreconditions`, `transform.swift:442–462`](../tools/src/transform.swift#L442), [`dataBuiltin`, `dafny.swift:641`](../tools/src/dafny.swift#L641).
- **Motivation:** `BuiltinOp` gives operations names, but frontend rewrites, positional argument arrays, executable checks, and mathematical value emission are maintained separately. SI-24 drops an eager argument before it reaches the IR; SI-25 reuses a constructor whose index-reset behavior is unsuitable for mutation. Both are local changes whose semantic obligations are easy to miss during review.
- **Scope:** Introduce a focused operation contract or typed construction helper that states operand roles, evaluation policy, required safety checks, and preserved representation fields. Distinguish construction from mutation explicitly. Reuse the same value semantics in specification and executable paths while keeping executable checks in `DafnyLowering`; preserve the existing single executable lowering path.
- **Acceptance:** Start with assertions and `Data` operations, backed by EN-17 fixtures. Adding an operation should require an explicit decision for every operand and representation invariant, rather than a permissive fallback or incidental constructor reuse. Review this small design before expanding it across the full frontend.

### EN-24: SDK discovery treats stderr warnings as part of the SDK path

- **Code:** [`SwiftCompiler.output`](../tools/src/sourcekit.swift#L540), [default SDK discovery in `resolvedContextArguments`](../tools/src/sourcekit.swift#L355).
- **Cause:** `output` directs stdout and stderr into the same pipe and returns the combined text on exit zero. SDK discovery then treats that entire string as a filesystem path. A successful `xcrun --sdk macosx --show-sdk-path` with a warning on stderr therefore becomes `could not locate the macOS SDK`.
- **Reproduction:** In the audit sandbox, `xcrun` exited zero with an existing SDK path on stdout and Xcode FSEvents/cache warnings on stderr. A configured workspace with a writable module cache and a verified constant-returning function failed SDK discovery without `-sdk`; supplying the discovered path explicitly passed verification. The warning is environmental, but conflating diagnostics with returned data is a tooling defect.
- **Acceptance:** Capture discovery stdout separately from stderr, retain stderr for failure diagnostics, and test both successful discovery with a stderr warning and nonzero discovery failure. A valid SDK path must remain usable when the discovery command emits warnings.
