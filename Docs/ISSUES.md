# Catalogue of Known Issues & Enhancements

> **Last audited:** `main` at `0d31ae8`, 2026-12-07 (`tools/src/` and release tooling)
>
> **Organization:** This document strictly separates **Part I: Soundness Issues (`SI-*`)** — cases where `swiftc` + LemmaSwift + Dafny accept a Swift program whose runtime behavior can trap or contradict the verified contract, or where an isolation guardrail can be bypassed — from **Part II: Non-Soundness Bugs & Enhancements (`EN-*`)** — fail-closed lowering bugs, false rejections, tooling/documentation defects, and testing or maintainability improvements.
>
> **Related:** [SUBSET.md](SUBSET.md), [SEMANTIC_TRANSLATION.md](SEMANTIC_TRANSLATION.md), [DESIGN_ARCHITECTURE.md](DESIGN_ARCHITECTURE.md)

Entries link to implementation or design evidence. Resolved soundness issues (with regression coverage in [`tools/test-soundness.sh`](../tools/test-soundness.sh)) are recorded in [§8](#8-selected-resolved-soundness-issues). Documented trust boundaries (intentional axioms and profile premises) are listed separately in [§7](#7-documented-trust-and-scope-assumptions).

**Release audit additions:** SI-24–SI-25 and EN-14–EN-18 below. Reproductions used a CLI freshly built from an immutable `0d31ae8` source snapshot, Apple Swift 6.4.2, and the configured default `swiftChecked` integer model. Both new soundness examples were checked with Dafny and compiled and executed as Swift; neither uses `extern` or `assume`. This is a targeted audit, not an exhaustive soundness claim.

**Release priorities:** Resolve the accepted-invalid-program findings in Part I before claiming sound verification for the affected operations; rejecting an unsupported operation is an acceptable interim fix. Strengthen negative-test diagnostics and add Swift/model comparison coverage (EN-16–EN-17), then fix the inspection/documentation inconsistencies (EN-14–EN-15). EN-18 is a focused follow-up refactor to make these obligations easier to review.

---

# Part I: Soundness Issues (`SI-*`)

## Summary Table (Open Soundness Issues)

| ID | Severity | Area | Summary | Status |
| --- | --- | --- | --- | --- |
| [SI-09](#si-09-substring-stringindex-aliasing-on-equal-content-strings) | **Medium** | Strings / `String.Index` | `SwiftTextIndex` tracks source by string value (`s1 == s2`) rather than identity/offset, allowing cross-string or stale `Substring` index reuse | Open |
| [SI-18](#si-18-specification-dialect-and-nested-local-function-edge-cases) | **Low** | Specifications | `undefined` unconditionally rewrites to `nil`; `requires`/`ensures` annotations on nested local `func` ignored (`\old(localVar)` and local-func trailing `assert` fixed) | Open (partial) |
| [SI-19](#si-19-remaining-extern-ignored-argument-validation-gaps) | **Medium** | `//@ extern` | `IgnoredExternArgValidator` still permits `PostfixOperatorExprSyntax`, trapping `MemberAccessExprSyntax`, string interpolation, and trapping default args (`inout`, `//@ pure` dropped params, `as!`, prefix ops, dict literals, `..<`/`...`, and unmatched args fixed) | Open (partial) |
| [SI-24](#si-24-assertion-calls-drop-eager-diagnostic-argument-evaluation) | **Medium** | Runtime assertions | `precondition`/`assert` lowering drops explicit `line:` evaluation, allowing a verified call to trap | Open; reproduced |
| [SI-25](#si-25-datainsert-resets-a-slices-startindex-in-the-model) | **High** | `Foundation.Data` | `insert(_:at:)` rebuilds sliced data with index zero and proves false postconditions about the resulting indices | Open; reproduced |

---

## 1. Type System, Equality, Hashability, and Generics

*(All previously tracked type-system / equality / generic-constraint soundness issues — `SI-01`, `SI-02`, `SI-03`, `SI-04` — are resolved; see §8 below.)*

---

## 2. Arithmetic, Ranges, Strings, and Expression Lowering

### SI-09: `Substring` `String.Index` aliasing on equal-content strings
- **Severity:** Medium
- **Code:** [`tools/src/dafny-support.swift`](../tools/src/dafny-support.swift), [`tools/src/expressions.swift`](../tools/src/expressions.swift)
- **Cause:** `SwiftTextIndex` identifies its owning string by character content (`source: string`) rather than buffer identity/offset, so an index from a `Substring` (whose Swift offset is relative to the base `String`) can pass `idx.source == copy` against an equal-content `String` or reassigned `Substring`.

### SI-24: Assertion calls drop eager diagnostic argument evaluation

- **Severity:** Medium; release blocker for the affected assertion calls.
- **Code:** [`runtimeAssertStatement`, `statements.swift:1196–1218`](../tools/src/statements.swift#L1196), especially the return after translating only the first argument at line 1216.
- **Cause:** The handler lowers the Boolean condition of `Swift.precondition`/`Swift.assert` and ignores the remaining arguments. Swift's explicit `line:` argument is evaluated eagerly, even when the condition is true. Dropping it also drops arithmetic checks and any calls in that expression. This is separate from SI-19: no trusted `extern` declaration is involved.
- **Reproduction:** Save as `Input.swift` in a configured module and run `lemmaswift check`:

  ```swift
  //@ verify
  //@ ensures \result == 7
  func checked(_ divisor: Int) -> Int {
    precondition(true, line: UInt(1 / divisor))
    return 7
  }
  ```

- **Observed:** Dafny reports `21 verified, 0 errors`. Compiling the same function with a caller that invokes `checked(0)` succeeds; executing it traps with `Division by zero`. There is no precondition excluding zero.
- **Fix / acceptance:** Preserve source-order evaluation and safety obligations for eager arguments, or reject explicit argument forms that cannot be modeled. Keep the message autoclosure's conditional evaluation distinct from eager `file:`/`line:` evaluation. Add a negative division-by-zero case and a positive case constrained by `requires divisor > 0` (also avoiding negative-to-`UInt` conversion); cover both `precondition` and `assert`.

### SI-25: `Data.insert` resets a slice's `startIndex` in the model

- **Severity:** High; release blocker for insertion into nonzero-origin `Data`.
- **Code:** [`dataMutationCall`, `statements.swift:1463–1471`](../tools/src/statements.swift#L1463), [`dataFromBytes`, `dafny.swift:645`](../tools/src/dafny.swift#L645).
- **Cause:** Insertion correctly converts the supplied index to a byte offset, then reconstructs the result with `.dataFromBytes`. That constructor emits `MakeSwiftData(bytes, 0)`. Swift insertion preserves the slice's existing `startIndex`.
- **Reproduction:**

  ```swift
  import Foundation

  //@ verify
  //@ ensures \result == 0
  func check() -> Int {
    let d = Data([10, 20, 30])
    var slice = d[1..<3]
    slice.insert(99, at: 1)
    return slice.startIndex
  }
  ```

- **Observed:** Dafny reports `21 verified, 0 errors`, but compiled Swift returns `1`. Changing the postcondition to the correct `\result == 1` produces a Dafny postcondition failure. Insertion into zero-origin data verifies successfully as a control.
- **Fix / acceptance:** Give insertion a representation-preserving operation that retains the receiver's `startIndex`, with bounds and resulting `endIndex` checks. Verify byte contents, `count`, `startIndex`, `endIndex`, and subsequent subscripting for both zero-origin data and slices. The false contract above must fail for its postcondition, and the corrected contract must pass.

---

## 3. Annotations, Specifications, and Ghost State

### SI-18: Specification dialect and nested local function edge cases
- **Severity:** Low
- **Code:** [`tools/src/spec.swift:164-167`](../tools/src/spec.swift), [`tools/src/annotations.swift:170-188`](../tools/src/annotations.swift), [`tools/src/statements.swift:1351-1419`](../tools/src/statements.swift)
- **Cause:** (`\old(localVar)` and trailing `//@ assert` on local functions were fixed in `b47e27c`.) Remaining edge cases:
  1. `SpecificationRewriter` unconditionally rewrites any identifier named `undefined` to `nil` (and `===`/`!==` to `==`/`!=`), even when a real parameter/local is named `undefined`.
  2. Declaration-level annotations (`requires`/`ensures`/`decreases`) on nested local `func` declarations are consumed by `AnnotationScanner` and ignored by `registerLocalFunction`.
  3. Trailing `//@ assert` on verified computed-property getters is still skipped (`resolve.swift:273`).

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

## 7. Documented Trust and Scope Assumptions

The following are **intentional, documented trust boundaries** rather than bugs (most are surfaced explicitly by `dafny audit` or stamped into generated headers):

- **`//@ extern` bodies and contracts** (`function {:axiom}` / `method {:axiom}` / `const {:axiom}`): trusted to match Swift behavior and visible to `dafny audit`.
- **`//@ assume` statements** (`assume {:axiom}`): trusted premises visible to `dafny audit`.
- **`//@ extern opaque(...)` types** (`type {:axiom} T(!new)` / `T(==, !new)`): trust value semantics / no shared mutable state on opaque classes, equivalence-relation `==`, and hash-consistent `Hashable` ([DESIGN_OPAQUE_TYPES.md](DESIGN_OPAQUE_TYPES.md)).
- **`stubModules` upstream fidelity:** assumes the real upstream module replaced by a stub does not add retroactive stdlib extensions that shadow modeled Swift/Foundation behavior ([DESIGN_STUB_MODULES.md](DESIGN_STUB_MODULES.md)).
- **`textProfile = "asciiNoCR"` caller premise:** unverified callers entering verified functions must pass ASCII strings without `\r` ([DESIGN_SWIFT_STRINGS.md](DESIGN_SWIFT_STRINGS.md)).
- **`integerModel = "mathematical"` opt-in unbounded-`Int` assumption:** `swiftChecked` is the default for both direct-file and configured workspaces and enforces 64-bit `Int` bounds (including on `Int(exactly:)`, `Int(str)`, `Int(str, radix:)`, and `Int(u)`). Explicitly configuring `integerModel = "mathematical"` deliberately models Swift `Int` as unbounded mathematical `int` (`ℤ`), omitting 64-bit overflow and range checks on `Int` operations and failable `Int` initializers.
- **Host/toolchain trust:** assumes a 64-bit Swift runtime matching the verified compiler target (`SwiftCompiler.validateIntegerTarget`), no memory exhaustion/stack overflow, and sound `swiftc`/`sourcekitd`/Dafny/Z3 execution.

---

## 8. Selected Resolved Soundness Issues

Major soundness issues already fixed in `tools/src/` (retained here as regression guardrails; `b47e27c` fixes are regression-locked by [`tools/test-soundness.sh`](../tools/test-soundness.sh)):

| Commit | Issue Resolved |
| --- | --- |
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
| [EN-08](#en-08-missing-fixed-width-integer-and-collection-stdlib-primitives) | **Small Enhancement** | Stdlib Primitives | `T(truncatingIfNeeded:)`, `bitWidth`, `leadingZeroBitCount`/`trailingZeroBitCount`, `quotientAndRemainder(dividingBy:)`, `~`, `Set(existingSet)`, `Array.enumerated()`, `String.lowercased()`/`firstIndex(of:)` | `swift-asn1`, `swift-certificates`, `swift-package-manager`, `wireguard-apple`, `bitwarden-ios` |
| [EN-10](#en-10-stdlib-and-external-modeled-type-extensions) | **Design Proposal** | Extensions | Generalizing `#ext:Foundation.Data` to concrete, constrained-generic (`extension Array where Element == UInt8`), unconstrained generic, and protocol extensions | [DESIGN_STDLIB_EXTENSIONS.md](DESIGN_STDLIB_EXTENSIONS.md) (`swift-asn1`, `swift-certificates`) |
| [EN-11](#en-11-custom-equatable-and-hashable-law-checking) | **Design Proposal** | Equality / Hashable | Verified custom `static func ==`, expression-pattern `switch`, lifted container equality, and automatic equivalence-relation law checking | [DESIGN_CUSTOM_EQUATABLE.md](DESIGN_CUSTOM_EQUATABLE.md) (`swift-http-types`, `swift-package-manager`, `wireguard-apple`) |
| [EN-12](#en-12-startindex-preserving-arrayslice-and-stringutf8view-byte-slices) | **Design Proposal** | Byte Slices | Sound `startIndex`-preserving `ArraySlice<T>` & `String.UTF8View` indexing, `popFirst()`, `firstIndex(where:)`, and range slicing (mirroring `SwiftData`) | `swift-asn1`, `swift-certificates`, `swift-http-structured-headers` (needs `DESIGN_ARRAY_SLICE.md`) |
| [EN-13](#en-13-throwing-initializers-custom-subscripts-property-observers-and-higher-order-closures) | **Design Proposal** | Language Core | `init(...) throws`, verified `subscript` getters/setters, `didSet`/`willSet` observers, `rethrows`/non-escaping closures, CoW storage, `Span`/byte buffers, `inout`, and mutable classes | [DESIGN_COW_STORAGE.md](DESIGN_COW_STORAGE.md), [DESIGN_SPAN_AND_BYTE_BUFFERS.md](DESIGN_SPAN_AND_BYTE_BUFFERS.md), [DESIGN_INOUT_AND_WRAPPING_ARITHMETIC.md](DESIGN_INOUT_AND_WRAPPING_ARITHMETIC.md), [DESIGN_MUTABLE_FINAL_CLASS.md](DESIGN_MUTABLE_FINAL_CLASS.md), [DESIGN_PROTOCOLS.md](DESIGN_PROTOCOLS.md) |
| [EN-14](#en-14-extract-omits-verified-initializers-and-computed-properties) | **Tooling Bug** | CLI inspection | `extract` reports no declarations for a file containing only a verified initializer and getter | Release audit; reproduced |
| [EN-15](#en-15-readme-reports-the-old-configured-integer-default) | **Documentation Bug** | Proof semantics | Root README says configured modules default to `mathematical`; the implementation defaults to `swiftChecked` | Release audit; source/output checked |
| [EN-16](#en-16-negative-soundness-tests-accept-unrelated-failures) | **Test Quality** | Regression harness | 70 negative cases use a helper that accepts any nonzero exit and discards diagnostics | `tools/test-soundness.sh` |
| [EN-17](#en-17-add-swiftmodel-conformance-tests-for-modeled-operations) | **Test Coverage** | Semantic models | Check supported operations against compiled Swift, including observable indices and eager argument evaluation | SI-24, SI-25 |
| [EN-18](#en-18-make-builtin-evaluation-and-representation-obligations-explicit) | **Maintainability** | Frontend / IR / backend | Make argument evaluation, safety checks, and representation invariants explicit when adding modeled operations | SI-24, SI-25; `BuiltinOp` lowering |

*(Previously tracked `EN-01`–`EN-06` and `EN-09` are resolved in `feat/en01-en09-quick-wins` with regression coverage in [`tools/test-soundness.sh`](../tools/test-soundness.sh) checks 36a–36f and verified in `swift-certificates` and `swift-asn1`.)*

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
  - Fixed-width integers: `T(truncatingIfNeeded:)` (sibling of `T(bitPattern:)`), `T.bitWidth` / `x.bitWidth`, `x.leadingZeroBitCount` / `x.trailingZeroBitCount`, `x.quotientAndRemainder(dividingBy:)`, unary bitwise NOT `~`, and `Int8`/`Int16` fixed-width kinds.
  - Collections & Strings: `Set<T>(existingSet)` identity constructor (`wireguard-apple`), `Array.enumerated()` (`swift-package-manager`, `bitwarden-ios`), `String.lowercased()` / `firstIndex(of:)` / `lastIndex(of:)` / `dropLast()` (`bitwarden-ios`, `KeePassium`, `swift-package-manager`).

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
- **Scope:** Sound `(bytes: seq<T>, startIndex: int)` model mirroring `SwiftData`, supporting `startIndex`, `endIndex`, `index(after:)`, `popFirst()`, `firstIndex(where:)`, bounds-checked `slice[i]` and `slice[lo..<hi]`, and `String.UTF8View` bridging — unlocks binary/wire codecs in `swift-asn1`, `swift-certificates` (`IPConstraints`, `DNSNames`, `ServerIdentityPolicy`), and `swift-http-structured-headers`.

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

### EN-14: `extract` omits verified initializers and computed properties

- **Code:** [`cli.swift:115–121`](../tools/src/cli.swift#L115), [`extract.swift:255–256`](../tools/src/extract.swift#L255).
- **Behavior:** `extractModule` collects functions, initializers, and computed properties, but the CLI serializes only `module.functions`.
- **Reproduction:** `lemmaswift extract Input.swift` returns `{"functions": []}` for the following file, while workspace `check` succeeds with `22 verified, 0 errors`:

  ```swift
  struct Box {
    let value: Int
    //@ verify
    //@ ensures \result.value == value
    init(_ value: Int) { self.value = value }
    //@ verify
    //@ ensures \result == value
    var copy: Int { value }
  }
  ```

- **Acceptance:** Expose the other selected declaration kinds and their contracts in a documented JSON schema. Preserve compatibility for existing consumers of `functions`, and test initializer-only, getter-only, and mixed files. Extraction remains an inspection command, not evidence of verification.

### EN-15: README reports the old configured integer default

- **Code:** [`README.md:103`](../README.md#L103) versus [`config.swift:219`](../tools/src/config.swift#L219); [`tools/README.md:88–91`](../tools/README.md#L88) already describes the new default.
- **Behavior:** The root README's “What a proof means” table says configured workspaces use unbounded `mathematical` arithmetic. Configuration parsing now defaults to `swiftChecked`; the audit's configs omit `integerModel` and the CLI reports `[swiftChecked, asciiNoCR]`.
- **Acceptance:** Update the public table and related release documentation together. Explain that executable `Int` arithmetic is checked by default, specification arithmetic remains mathematical, and unbounded executable arithmetic requires explicit opt-in. Keep one authoritative description of the defaults and check its examples during release review.

### EN-16: Negative soundness tests accept unrelated failures

- **Code:** [`expect_fail`, `test-soundness.sh:15–23`](../tools/test-soundness.sh#L15); compare [`expect_fail_matching`, lines 25–40](../tools/test-soundness.sh#L25) and the diagnostic checks in [`test-verification.sh`](../tools/test-verification.sh).
- **Evidence:** At the audit baseline, 70 cases invoke `expect_fail`. It redirects both output streams to `/dev/null` and treats every nonzero exit as the expected rejection. For example, `trailing-assert-fn` still counts as passing if a Swift type-checking error prevents its false assertion from ever reaching Dafny. A CLI crash or compiler configuration error has the same result. Other positive cases do not establish why this particular case failed.
- **Acceptance:** Migrate these cases to explicit expected diagnostics or structured failure categories; reject abnormal termination and retain the failing transcript. Pair semantic negatives with nearby valid controls, including pure annotations where a test needs function-body reasoning. A regression should fail if its intended obligation is removed or if the fixture stops reaching that obligation.

### EN-17: Add Swift/model conformance tests for modeled operations

- **Code:** [`test-soundness.sh`](../tools/test-soundness.sh), [`dataMutationCall`, `statements.swift:1463`](../tools/src/statements.swift#L1463), [`dataBuiltin`, `dafny.swift:641`](../tools/src/dafny.swift#L641), [`emitBuiltinPreconditions`, `transform.swift:462`](../tools/src/transform.swift#L462).
- **Motivation:** Proving generated Dafny establishes properties of the emitted model. SI-25 demonstrates that the model itself can have the wrong result; SI-24 demonstrates missing evaluation. The relevant soundness fixtures currently invoke the verifier without also executing their Swift behavior.
- **Scope:** Add a small deterministic suite that compiles and runs ordinary Swift examples and checks that LemmaSwift accepts their true contracts and rejects deliberately false ones. Start with `Data` operations on slices and zero-origin values, integer boundaries, argument evaluation, and throwing/mutating calls. For `Data`, compare bytes and indices, not just counts. Run expected traps in a child process and distinguish the intended trap from compilation or launch failure.
- **Acceptance:** The suite detects both new SI examples on the audit baseline, passes their corrected implementations, and runs in the existing CI gate using the supported Swift/Dafny versions. Record tool versions with failures. This supplements proof tests; finite runtime examples are not a soundness proof.

### EN-18: Make builtin evaluation and representation obligations explicit

- **Code:** [`BuiltinOp`, `ir.swift:158`](../tools/src/ir.swift#L158), [`VerificationExpression.builtin`, `ir.swift:431`](../tools/src/ir.swift#L431), [`runtimeAssertStatement`, `statements.swift:1196`](../tools/src/statements.swift#L1196), [`builtinExpression` / `emitBuiltinPreconditions`, `transform.swift:442–462`](../tools/src/transform.swift#L442), [`dataBuiltin`, `dafny.swift:641`](../tools/src/dafny.swift#L641).
- **Motivation:** `BuiltinOp` gives operations names, but frontend rewrites, positional argument arrays, executable checks, and mathematical value emission are maintained separately. SI-24 drops an eager argument before it reaches the IR; SI-25 reuses a constructor whose index-reset behavior is unsuitable for mutation. Both are local changes whose semantic obligations are easy to miss during review.
- **Scope:** Introduce a focused operation contract or typed construction helper that states operand roles, evaluation policy, required safety checks, and preserved representation fields. Distinguish construction from mutation explicitly. Reuse the same value semantics in specification and executable paths while keeping executable checks in `DafnyLowering`; preserve the existing single executable lowering path.
- **Acceptance:** Start with assertions and `Data` operations, backed by EN-17 fixtures. Adding an operation should require an explicit decision for every operand and representation invariant, rather than a permissive fallback or incidental constructor reuse. Review this small design before expanding it across the full frontend.
