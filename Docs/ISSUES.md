# Catalogue of Known Issues & Enhancements

> **Last audited:** `main` (`tools/src/`)  
> **Organization:** This document strictly separates **Part I: Soundness Issues (`SI-*`)** — cases where `swiftc` + LemmaSwift + Dafny accept a Swift program whose runtime behavior can trap or contradict the verified contract, or where an isolation guardrail can be bypassed — from **Part II: Non-Soundness Bugs & Enhancements (`EN-*`)** — fail-closed lowering bugs, false rejections, and feature/coverage gaps surfaced by real-world case studies.  
> **Related:** [SUBSET.md](SUBSET.md), [SEMANTIC_TRANSLATION.md](SEMANTIC_TRANSLATION.md), [DESIGN_ARCHITECTURE.md](DESIGN_ARCHITECTURE.md)

Every open entry below is backed by exact file/line citations in [`tools/src/`](../tools/src/) and a concrete example. Resolved soundness issues (with regression coverage in [`tools/test-soundness.sh`](../tools/test-soundness.sh)) are recorded in [§8](#8-selected-resolved-soundness-issues). Documented trust boundaries (intentional axioms and profile premises) are listed separately in [§7](#7-documented-trust-and-scope-assumptions).

---

# Part I: Soundness Issues (`SI-*`)

## Summary Table (Open Soundness Issues)

| ID | Severity | Area | Summary | Status |
| --- | --- | --- | --- | --- |
| [SI-01](#si-01-remaining-structural-equatablehashable-synthesis-gate-edge-cases) | **High** | Nominals / Equality | Remaining structural `Equatable`/`Hashable` synthesis gate gaps: `#if`-wrapped extensions, `typealias` extensions, and local/imported protocol extensions overriding `hash(into:)` or `==` (`==` direct call sites fixed) | Open (partial) |
| [SI-03](#si-03-generic-t-equatable--t-hashable-constraint-conflation-and-spelling) | **Medium** | Generics | `Equatable` vs `Hashable` conflated into one set and recognized by syntax spelling (concrete call-site and nominal instantiation checks fixed) | Open (partial) |
| [SI-09](#si-09-substring-stringindex-aliasing-on-equal-content-strings) | **Medium** | Strings / `String.Index` | `SwiftTextIndex` tracks source by string value (`s1 == s2`) rather than identity/offset, allowing cross-string or stale `Substring` index reuse | Open |
| [SI-11](#si-11-mathematical-mode-disagrees-with-64-bit-failable-initializers) | **Medium** | Integer Model | Default `mathematical` mode omits 64-bit bounds on `Int(exactly:)`, `Int(str)`, `Int(str, radix:)`, and `Int(u)`, verifying unsound `!` unwraps (`BitShlInt` fixed) | Open (partial) |
| [SI-18](#si-18-specification-dialect-and-nested-local-function-edge-cases) | **Low** | Specifications | `undefined` unconditionally rewrites to `nil`; `requires`/`ensures` annotations on nested local `func` ignored (`\old(localVar)` and local-func trailing `assert` fixed) | Open (partial) |
| [SI-19](#si-19-remaining-extern-ignored-argument-validation-gaps) | **Medium** | `//@ extern` | `IgnoredExternArgValidator` still permits `PostfixOperatorExprSyntax`, trapping `MemberAccessExprSyntax`, string interpolation, and trapping default args (`inout`, `//@ pure` dropped params, `as!`, prefix ops, dict literals, `..<`/`...`, and unmatched args fixed) | Open (partial) |
| [SI-20](#si-20-stubmodules-rule-3-typealias-extension-bypass) | **High** | `stubModules` | Rule 3 (`validateStubModuleExtensions`) can still be bypassed in a stub via `typealias MyInt = Int; extension MyInt { ... }` (Rule 1 non-opaque `==`, `.` masking, and sugar/protocol extensions fixed) | Open (partial) |

---

## 1. Type System, Equality, Hashability, and Generics

### SI-01: Remaining structural `Equatable`/`Hashable` synthesis gate edge cases
- **Severity:** High
- **Code:** [`tools/src/nominals.swift:129-139, 158-191, 445-479, 532-549`](../tools/src/nominals.swift)
- **Cause:** Commit `b47e27c` tightened `equalityExpression` to require `opBinding.moduleName == "Swift" || opBinding.isSynthesized` (blocking free top-level `func ==`/`!=` and `typealias`-extension `==` at direct equality sites). However, `NominalCatalog` / `nominalShape` still rely on syntactic scanning of top-level extensions and miss paths that can supply a nonstructural `hash(into:)` or `==` witness:
  1. **Top-level `#if`-wrapped extensions** (`nominals.swift:158-190`): `NominalCatalog.init` skips `IfConfigDeclSyntax`.
  2. **`typealias` extensions** (`nominals.swift:129-139`): `typeIdentity` rejects `.typealias` symbols, so `extension AliasForStruct { func hash(into:) }` or `extension AliasForStruct: Hashable { ... }` is skipped.
  3. **Protocol extensions on allowlisted protocols** (local or in imported `.swiftmodule` dependencies): e.g. `extension Hashable where Self: Identifiable { func hash(into:) ... }` or `extension Equatable where Self: Identifiable { static func == ... }` overrides compiler synthesis (note that `a == b` still resolves via `cursorInfo` to `Swift.Equatable.==`, while SourceKit's `indexsource` records the concrete implicit witness).

### SI-03: Generic `T: Equatable` / `T: Hashable` constraint conflation and spelling
- **Severity:** Medium
- **Code:** [`tools/src/nominals.swift:72-94`](../tools/src/nominals.swift), [`tools/src/extract.swift:48-54`](../tools/src/extract.swift), [`tools/src/types.swift:442-443, 453`](../tools/src/types.swift)
- **Cause:** Commit `b47e27c` added concrete call-site (`checkGenericEquatableBounds`) and nominal-instantiation (`NominalModels.reference`) validation for `Equatable`/`Hashable` type arguments. Remaining gaps:
  1. `Equatable` and `Hashable` generic bounds are recognized by raw syntax spelling (`"Equatable"`, `"Hashable"`) without verifying `symbol.moduleName == "Swift"`.
  2. Both constraints are stored in a single `equatableGenerics` set, so `T: Hashable` is checked with `supportsEquality` rather than `supportsHashability` (relevant for `opaque(equatable)` types).

---

## 2. Arithmetic, Ranges, Strings, and Expression Lowering

### SI-09: `Substring` `String.Index` aliasing on equal-content strings
- **Severity:** Medium
- **Code:** [`tools/src/dafny-support.swift`](../tools/src/dafny-support.swift), [`tools/src/expressions.swift`](../tools/src/expressions.swift)
- **Cause:** `SwiftTextIndex` identifies its owning string by character content (`source: string`) rather than buffer identity/offset, so an index from a `Substring` (whose Swift offset is relative to the base `String`) can pass `idx.source == copy` against an equal-content `String` or reassigned `Substring`.

### SI-11: `mathematical` mode disagrees with 64-bit failable initializers
- **Severity:** Medium
- **Code:** [`tools/src/config.swift:219`](../tools/src/config.swift), [`tools/src/dafny.swift:577, 599-603, 729-731, 742-744`](../tools/src/dafny.swift)
- **Cause:** In the default configured `integerModel = "mathematical"`, `Int(exactly: u)`, `Int(str)`, `Int(str, radix:)`, and `Int(u)` omit 64-bit bounds. Unlike ordinary arithmetic overflow, `Int(exactly: UInt64.max)!` and `Int("18446744073709551615")!` return `nil` in Swift (trapping on `!`), whereas Dafny proves them non-`nil`. (`BitShlInt` 64-bit upper bound was fixed in `b47e27c`.)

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

### SI-20: `stubModules` Rule 3 `typealias` extension bypass
- **Severity:** High
- **Code:** [`tools/src/resolve.swift:985-1035`](../tools/src/resolve.swift)
- **Cause:** Rule 1 now requires stub-defined `==`/`!=` to involve an allowed `opaque(equatable)` type, and Rule 3 checks direct/sugared/stdlib-protocol extensions. However, Rule 3 inspects `ExtensionDeclSyntax.extendedType` syntactically and can still be bypassed in a stub via `public typealias MyInt = Int; extension MyInt { ... }`.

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
- **`integerModel = "mathematical"` overflow exclusion:** deliberately models Swift `Int` as unbounded mathematical `int` and does not claim 64-bit `Int` overflow safety (note [SI-11](#si-11-mathematical-mode-disagrees-with-64-bit-failable-initializers) for non-overflow failable-init discrepancies).
- **Host/toolchain trust:** assumes a 64-bit Swift runtime matching the verified compiler target (`SwiftCompiler.validateIntegerTarget`), no memory exhaustion/stack overflow, and sound `swiftc`/`sourcekitd`/Dafny/Z3 execution.

---

## 8. Selected Resolved Soundness Issues

Major soundness issues already fixed in `tools/src/` (retained here as regression guardrails; `b47e27c` fixes are regression-locked by [`tools/test-soundness.sh`](../tools/test-soundness.sh)):

| Commit | Issue Resolved |
| --- | --- |
| `main` (SI-22) | **Resolved SI-22 (69 checks in [`tools/test-soundness.sh`](../tools/test-soundness.sh) + unit tests in [`tools/fixtures/workspace-contract-tests.swift`](../tools/fixtures/workspace-contract-tests.swift)):** Added [`tools/src/proof_additions.swift`](../tools/src/proof_additions.swift) (modeled on `LemmaScript/tools/src/dafny-proof-additions.ts` and hardened for LemmaSwift) with a full Dafny lexer, per-line token-identity checks on kept generated lines, rejection of bypass constructs (`assume`, `expect`, `decreases *`, `{:axiom}`, `@Axiom`, `{:verify ...}` != `true`, `{:only}`, `@VerifyOnly`, `{:extern}`, `{:termination ...}` != `true`, `include`), generated-header integrity (no added `requires`, clause extensions, or splits), bodyless authored-callable rejection, generated-body integrity (balanced added blocks, no `return`/`break`/`continue`, no bare assignments `:=`/`:|`, no shadowing of generated identifiers at generated block level, no expression tampering in generated function bodies), non-`\n` line-break rejection, `__LemmaSwiftSupport.dfy` immutability, standalone `proofFiles` validation, and `dafny audit` reconciliation in `verifyStagedModule` against Swift-emitted `{:axiom}`/`assume {:axiom}` lines. |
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
| `a2dff8b` | Added `stubModules` isolation Rules 1 & 3 and manifest hashing (remaining bypasses tracked in [SI-20](#si-20-stubmodules-rule-3-typealias-extension-bypass)). |

---

# Part II: Non-Soundness Bugs, Friction, & Enhancements (`EN-*`)

> **Soundness impact:** **None** — every item in Part II is **fail-closed** (LemmaSwift either rejects valid Swift input or emits Dafny that fails Dafny resolution/verification; none allows an invalid proof to pass).

## Summary Table (Open Non-Soundness Issues & Enhancements)

| ID | Category | Area | Summary | Motivating Case Study / Design Doc |
| --- | --- | --- | --- | --- |
| [EN-01](#en-01-struct-initializers-assigning-directly-to-self--expr) | **Lowering Bug** | Initializers | `struct` `init` / `init?` assigning `self = expr` (e.g. `self = .ecdsaWithSHA256`) emits unresolved `self` and field local `v` in Dafny | `swift-certificates` (`SignatureAlgorithm.init?(rfc8446SignatureSchemeValue:)`) |
| [EN-02](#en-02-parameter-attributes-on-unverified-methods-rejected-by-nominalboundarycheck) | **False Rejection** | Nominals | `NominalBoundaryCheck` rejects parameter attributes (e.g. `@ExtensionsBuilder`) on unverified methods/initializers inside modeled structs | `swift-certificates` (`Certificate.Extensions.init(@ExtensionsBuilder ...)`) |
| [EN-03](#en-03-local-nested-func-calls-inside-subexpressions-and-collection-closures) | **Lowering Bug** | Local Functions | Non-capturing nested `func` calls are only inlined at statement level, failing inside boolean subexpressions and `contains(where:)` closures | `swift-certificates` (`CandidatePartialChain.contains(certificate:)`) |
| [EN-04](#en-04-try-on-throwing-computed-properties-get-throws) | **Small Enhancement** | Throws / Properties | `try?` rejects throwing computed properties (`get throws`), accepting only direct function calls or `Result.get()` | `swift-certificates` (`Certificate.issuerPreference(subjectAKI:)`) |
| [EN-05](#en-05-synthesized-protocol-associated-type-aliases-collectionelement) | **Small Enhancement** | Types / Nominals | Synthesized associated typealiases (e.g. `ExtendedKeyUsage.Element` from `RandomAccessCollection`) are not resolved by `NominalCatalog.typealiases` | `swift-certificates` (`ExtendedKeyUsage.{append, insert, remove}`) |
| [EN-06](#en-06-switch-expression-patterns-over-struct-and-opaqueequatable-static-constants) | **Small Enhancement** | Pattern Matching | `scalarSwitch` rejects `switch` cases matching `static let` constants on `struct` or `opaque(equatable)` types | `swift-certificates` (`SignatureAlgorithm.{init, isECDSA, isRSA, rfc8446SignatureSchemeValue}`, `ExtendedKeyUsage.Usage.init(oid:)`) |
| [EN-07](#en-07-ignored-diagnostic-reason-string-on-extern-error-factory-static-funcs) | **Small Enhancement** | `//@ extern` | `//@ extern` error `init` ignores uncontracted `reason: String`, whereas `//@ extern` `static func` error factories require modeling interpolated `reason:` strings | `swift-certificates` (`CertificateError.duplicateOID`/`unsupportedSignatureAlgorithm`), `swift-asn1` (`ASN1Error.invalidASN1Object`) |
| [EN-08](#en-08-missing-fixed-width-integer-and-collection-stdlib-primitives) | **Small Enhancement** | Stdlib Primitives | `T(truncatingIfNeeded:)`, `bitWidth`, `leadingZeroBitCount`/`trailingZeroBitCount`, `quotientAndRemainder(dividingBy:)`, `~`, `Set(existingSet)`, `Array.enumerated()`, `String.lowercased()`/`firstIndex(of:)` | `swift-asn1`, `swift-certificates`, `swift-package-manager`, `wireguard-apple`, `bitwarden-ios` |
| [EN-09](#en-09-read-only-getter-verification-on-getset-computed-properties) | **Small Enhancement** | Properties | Computed properties with both `get` and `set` cannot have their `get` accessor verified independently | `swift-asn1` (`UTCTime.{year, month, day, hours, minutes, seconds}` -> `UTCTime.<`) |
| [EN-10](#en-10-stdlib-and-external-modeled-type-extensions) | **Design Proposal** | Extensions | Generalizing `#ext:Foundation.Data` to concrete, constrained-generic (`extension Array where Element == UInt8`), unconstrained generic, and protocol extensions | [DESIGN_STDLIB_EXTENSIONS.md](DESIGN_STDLIB_EXTENSIONS.md) (`swift-asn1`, `swift-certificates`) |
| [EN-11](#en-11-custom-equatable-and-hashable-law-checking) | **Design Proposal** | Equality / Hashable | Verified custom `static func ==`, expression-pattern `switch`, lifted container equality, and automatic equivalence-relation law checking | [DESIGN_CUSTOM_EQUATABLE.md](DESIGN_CUSTOM_EQUATABLE.md) (`swift-http-types`, `swift-package-manager`, `wireguard-apple`) |
| [EN-12](#en-12-startindex-preserving-arrayslice-and-stringutf8view-byte-slices) | **Design Proposal** | Byte Slices | Sound `startIndex`-preserving `ArraySlice<T>` & `String.UTF8View` indexing, `popFirst()`, `firstIndex(where:)`, and range slicing (mirroring `SwiftData`) | `swift-asn1`, `swift-certificates`, `swift-http-structured-headers` (needs `DESIGN_ARRAY_SLICE.md`) |
| [EN-13](#en-13-throwing-initializers-custom-subscripts-property-observers-and-higher-order-closures) | **Design Proposal** | Language Core | `init(...) throws`, verified `subscript` getters/setters, `didSet`/`willSet` observers, `rethrows`/non-escaping closures, CoW storage, `Span`/byte buffers, `inout`, and mutable classes | [DESIGN_COW_STORAGE.md](DESIGN_COW_STORAGE.md), [DESIGN_SPAN_AND_BYTE_BUFFERS.md](DESIGN_SPAN_AND_BYTE_BUFFERS.md), [DESIGN_INOUT_AND_WRAPPING_ARITHMETIC.md](DESIGN_INOUT_AND_WRAPPING_ARITHMETIC.md), [DESIGN_MUTABLE_FINAL_CLASS.md](DESIGN_MUTABLE_FINAL_CLASS.md), [DESIGN_PROTOCOLS.md](DESIGN_PROTOCOLS.md) |

---

## 9. Lowering & Frontend Bugs (Fail-Closed)

### EN-01: `struct` initializers assigning directly to `self = expr`
- **Code:** [`tools/src/resolve.swift:871`](../tools/src/resolve.swift) (`lowerInitializerBody`)
- **Behavior:** `lowerInitializerBody` supports `self = expr` in `enum` and `Foundation.Data` initializers and `self.init(...)` delegation in `struct` initializers, but for a `struct` `init` / `init?` that assigns directly to `self = <staticConstantOrValue>` (e.g. `Certificate.SignatureAlgorithm.init?(rfc8446SignatureSchemeValue:)` assigning `self = .ecdsaWithSHA256`), it declares per-field locals (`var v: ...`) and reconstructs `var self := MakeT(v)` at the end, causing Dafny resolution errors (`unresolved identifier: self` and `unresolved identifier: v`).
- **Fix sketch:** Detect whole-`self` assignment in `struct` initializers (just as `enum` / `Data` initializers do) and declare `var self: T` directly instead of per-field locals when `self` is assigned as a whole.

### EN-02: Parameter attributes on unverified methods rejected by `NominalBoundaryCheck`
- **Code:** [`tools/src/nominals.swift:460-472`](../tools/src/nominals.swift)
- **Behavior:** `NominalBoundaryCheck` skips `CodeBlockSyntax` bodies but walks `AttributeSyntax` on `FunctionParameterSyntax` inside unverified methods and initializers. A `@resultBuilder` parameter attribute such as `public init(@ExtensionsBuilder builder: () throws -> ...) throws` on `Certificate.Extensions` causes LemmaSwift to refuse modeling the entire struct (`Cannot model Extensions: attribute syntax '@ExtensionsBuilder' may alter stored shape or provide a custom witness`), even though a parameter attribute on an unverified initializer cannot alter stored fields or protocol conformances.
- **Fix sketch:** In `NominalBoundaryCheck`, skip parameter clauses of unverified `FunctionDeclSyntax` / `InitializerDeclSyntax` (or check `AttributeSyntax` only on the nominal declaration itself, stored `VariableDeclSyntax` members, and extension headers).

### EN-03: Local nested `func` calls inside subexpressions and collection closures
- **Code:** [`tools/src/expressions.swift:42, 445`](../tools/src/expressions.swift), [`tools/src/expressions-stdlib.swift:976-996`](../tools/src/expressions-stdlib.swift), [`tools/src/statements.swift`](../tools/src/statements.swift)
- **Behavior:** Non-capturing nested local `func` helpers (e.g. `func match(_ left: Certificate, _ right: Certificate) -> Bool` inside `CandidatePartialChain.contains(certificate:)`) fail with `Call target must be a selected verified function: match` when invoked inside a boolean expression (`... || match(self.currentTip, certificate)`) or inside a `collectionClosure` (`self.chain.contains(where: { match($0, certificate) })`).
- **Fix sketch:** Allow pure, single-expression (or `derivedLogicalBody`-convertible) non-capturing local functions to inline inside `ExpressionTranslator.callExpression` and propagate `localFunctions` into `translateTotalClosure`.

### EN-04: `try?` on throwing computed properties (`get throws`)
- **Code:** [`tools/src/expressions-stdlib.swift:654-675`](../tools/src/expressions-stdlib.swift) (`translateTryExpression`), [`tools/src/expressions.swift:537-546`](../tools/src/expressions.swift) (`verifiedComputedProperty`)
- **Behavior:** Commit `c7fa0a7` added `get throws` computed properties, but `verifiedComputedProperty` returns `.call(...)` without wrapping in `.tryPropagate(...)`, so `try? self.extensions.subjectKeyIdentifier` fails with `'try?' currently supports a direct throwing call or Result.get()`.
- **Fix sketch:** Wrap throwing `verifiedComputedProperty` calls with `wrapThrowingCall` (matching `verifiedMemberCall`), enabling `try`, `try?`, and `do`/`catch` on `get throws` properties.

---

## 10. Small, General Frontend & Stdlib Enhancements

### EN-05: Synthesized protocol associated-type aliases (`Collection.Element`)
- **Code:** [`tools/src/nominals.swift`](../tools/src/nominals.swift), [`tools/src/types.swift`](../tools/src/types.swift)
- **Behavior:** When a struct conforms to `RandomAccessCollection` (e.g. `ExtendedKeyUsage`), Swift synthesizes `ExtendedKeyUsage.Element == ExtendedKeyUsage.Usage` without an explicit `typealias Element = Usage` declaration. Methods taking `_ usage: Element` fail with `No verification model for type 'X509.ExtendedKeyUsage.Element'`.
- **Fix sketch:** Resolve unknown nested type spellings via SourceKit's canonicalized type / underlying typealias target (or extract synthesized `Collection.Element` from `subscript(position:)` return type when present).

### EN-06: `switch` expression patterns over `struct` and `opaque(equatable)` static constants
- **Code:** [`tools/src/statements-switch.swift:430-491`](../tools/src/statements-switch.swift)
- **Behavior:** `scalarSwitchLiteral` currently handles only integers, `Character`, `String`, `Bool`, and `enum` cases. Idiomatic Swift "open enum" structs (`Certificate.SignatureAlgorithm` switching on `.ecdsaWithSHA256`, `.sha256WithRSAEncryption`) and `opaque(equatable)` types (`ASN1ObjectIdentifier` switching on `.ExtendedKeyUsage.serverAuth`) are rejected.
- **Fix sketch:** Allow `scalarSwitchLiteral` to accept pure `static let` / `//@ extern //@ pure` constant expressions of any type satisfying `supportsEquality` (and later custom `==` per [DESIGN_CUSTOM_EQUATABLE.md](DESIGN_CUSTOM_EQUATABLE.md)), lowering each arm to `subject == pattern`.

### EN-07: Ignored diagnostic `reason: String` on `//@ extern` error factory `static func`s
- **Code:** [`tools/src/resolve.swift:402-432`](../tools/src/resolve.swift) vs. [`tools/src/resolve.swift:610-633`](../tools/src/resolve.swift)
- **Behavior:** `initializerSignature` ignores uncontracted `String` diagnostic parameters on `//@ extern` `Error` initializers (subject to `IgnoredExternArgValidator`), whereas `signature` treats `reason: String` on `//@ extern` error factory `static func`s (`CertificateError.duplicateOID(reason:)`, `ASN1Error.invalidASN1Object(reason:)`) as modeled `SwiftText`, rejecting interpolated diagnostic strings like `"duplicate \(oldExtension)"`.
- **Note:** Any extension here must coordinate with [SI-19](#si-19-remaining-extern-ignored-argument-validation-gaps) so interpolated expressions in ignored diagnostic arguments cannot trap or mutate state.

### EN-08: Missing fixed-width integer and collection stdlib primitives
- **Code:** [`tools/src/expressions-stdlib.swift`](../tools/src/expressions-stdlib.swift), [`tools/src/expressions.swift`](../tools/src/expressions.swift), [`tools/src/dafny.swift`](../tools/src/dafny.swift), [`tools/src/dafny-support.swift`](../tools/src/dafny-support.swift)
- **Candidates (each small and 1-to-1 with existing builtins):**
  - Fixed-width integers: `T(truncatingIfNeeded:)` (sibling of `T(bitPattern:)`), `T.bitWidth` / `x.bitWidth`, `x.leadingZeroBitCount` / `x.trailingZeroBitCount`, `x.quotientAndRemainder(dividingBy:)`, unary bitwise NOT `~`, and `Int8`/`Int16` fixed-width kinds.
  - Collections & Strings: `Set<T>(existingSet)` identity constructor (`wireguard-apple`), `Array.enumerated()` (`swift-package-manager`, `bitwarden-ios`), `String.lowercased()` / `firstIndex(of:)` / `lastIndex(of:)` / `dropLast()` (`bitwarden-ios`, `KeePassium`, `swift-package-manager`).

### EN-09: Read-only getter verification on `get`/`set` computed properties
- **Code:** [`tools/src/extract.swift`](../tools/src/extract.swift)
- **Behavior:** Computed properties that declare both `get` and `set` (such as `UTCTime.{year, month, day, hours, minutes, seconds}` in `swift-asn1`) cannot currently be verified for pure read access even when callers like `UTCTime.<` only read the getter.
- **Fix sketch:** Allow `//@ verify` on `get`/`set` computed properties to model the `get` accessor as a verified read-only property (rejecting writes through the setter unless setter verification is also implemented).

---

## 11. Architectural Enhancements (Require Design Review)

These capabilities cross major semantic or architectural boundaries and should be implemented only from reviewed `DESIGN_*.md` specifications:

### EN-10: Stdlib and external modeled-type extensions
- **Design Doc:** [DESIGN_STDLIB_EXTENSIONS.md](DESIGN_STDLIB_EXTENSIONS.md)
- **Scope:** Compiler-backed canonical owner resolution for concrete stdlib value extensions (`extension Int`, `extension UInt`, `extension UInt8`), constrained generic extensions (`extension Array where Element == UInt8`, `extension [UInt8]`), unconstrained generic container extensions (`extension Array`), and monomorphized protocol extensions (`extension FixedWidthInteger`).

### EN-11: Custom `Equatable` and `Hashable` law checking
- **Design Doc:** [DESIGN_CUSTOM_EQUATABLE.md](DESIGN_CUSTOM_EQUATABLE.md)
- **Scope:** Verified custom `static func ==`, expression-pattern `switch`, lifted container equality (`SwiftEq_<Composite>`), and automatic reflexivity/symmetry/transitivity/`Hashable` compatibility lemmas (directly catches production bugs like `HTTPFields.==` in `swift-http-types` and `VersionSetSpecifier.==` in `swift-package-manager`).

### EN-12: `startIndex`-preserving `ArraySlice<T>` and `String.UTF8View` byte slices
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
