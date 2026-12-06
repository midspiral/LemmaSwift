# Catalogue of Known Soundness Issues

> **Last audited:** branch `fix/soundness-audit` (`tools/src/`)  
> **Scope:** Cases where `swiftc` + LemmaSwift + Dafny accept a Swift program whose runtime behavior can trap or contradict the verified contract, or where a documented verification/isolation guardrail can be bypassed.  
> **Related:** [SUBSET.md](SUBSET.md), [SEMANTIC_TRANSLATION.md](SEMANTIC_TRANSLATION.md), [DESIGN_ARCHITECTURE.md](DESIGN_ARCHITECTURE.md)

Every open entry below is backed by exact file/line citations in [`tools/src/`](../tools/src/) and a concrete counterexample. Issues resolved on this branch (with regression coverage in [`tools/test-soundness.sh`](../tools/test-soundness.sh)) are recorded in [§8](#8-selected-resolved-soundness-issues). Documented trust boundaries (intentional axioms and profile premises) are listed separately in [§7](#7-documented-trust-and-scope-assumptions).

---

## Summary Table (Open Issues)

| ID | Severity | Area | Summary | Status |
| --- | --- | --- | --- | --- |
| [SI-01](#si-01-remaining-structural-equatablehashable-synthesis-gate-edge-cases) | **High** | Nominals / Equality | Remaining structural `Equatable`/`Hashable` synthesis gate gaps: `#if`-wrapped extensions, `typealias` extensions, and local/imported protocol extensions overriding `hash(into:)` or `==` (`==` direct call sites fixed) | Open (partial) |
| [SI-03](#si-03-generic-t-equatable--t-hashable-constraint-conflation-and-spelling) | **Medium** | Generics | `Equatable` vs `Hashable` conflated into one set and recognized by syntax spelling (concrete call-site and nominal instantiation checks fixed) | Open (partial) |
| [SI-05](#si-05-collection-closures-evaluate-bodies-in-mathematical-mode) | **High** | Closures / Checked Ints | `.collectionClosure`, `.zipMap`, and `.dictionaryMerge` emit bodies with `execution: false`, skipping `swiftChecked` overflow and trap checks (`Array.firstIndex(of:)` target hoisting fixed) | Open (partial) |
| [SI-06](#si-06-direct-expression-lowering-bypasses-in-dafnylowering) | **High** | Lowering / `swiftChecked` | `.matched` `switch` expressions and `while` `directCondition` call `context.expression(..., execution: true)` directly, bypassing `DafnyLowering` assertions (`BitShlInt`, signed fixed-width `%` overflow, `.errorErase`, and constant-body closure receivers fixed) | Open (partial) |
| [SI-09](#si-09-substring-stringindex-aliasing-on-equal-content-strings) | **Medium** | Strings / `String.Index` | `SwiftTextIndex` tracks source by string value (`s1 == s2`) rather than identity/offset, allowing cross-string or stale `Substring` index reuse | Open |
| [SI-11](#si-11-mathematical-mode-disagrees-with-64-bit-failable-initializers) | **Medium** | Integer Model | Default `mathematical` mode omits 64-bit bounds on `Int(exactly:)`, `Int(str)`, `Int(str, radix:)`, and `Int(u)`, verifying unsound `!` unwraps (`BitShlInt` fixed) | Open (partial) |
| [SI-12](#si-12-evaluation-order-and-duplicate-evaluation-edge-cases) | **Medium** | Lowering | Duplicate/reversed evaluation in nested mutations (`a[idx][k] = v`, `a[idx].append`/`insert`/`remove`/`formUnion`), `reduce`, `Data[range]`, `Data.firstIndex`/`lastIndex` (`Swift.max`, `Data` `self.init(d)`, `a[idx] += v`, and `tupleSwitchExpression` fixed) | Open (partial) |
| [SI-18](#si-18-specification-dialect-and-nested-local-function-edge-cases) | **Low** | Specifications | `undefined` unconditionally rewrites to `nil`; `requires`/`ensures` annotations on nested local `func` ignored (`\old(localVar)` and local-func trailing `assert` fixed) | Open (partial) |
| [SI-19](#si-19-remaining-extern-ignored-argument-validation-gaps) | **Medium** | `//@ extern` | `IgnoredExternArgValidator` still permits `PostfixOperatorExprSyntax`, trapping `MemberAccessExprSyntax`, string interpolation, and trapping default args (`inout`, `//@ pure` dropped params, `as!`, prefix ops, dict literals, `..<`/`...`, and unmatched args fixed) | Open (partial) |
| [SI-20](#si-20-stubmodules-rule-3-typealias-extension-bypass) | **High** | `stubModules` | Rule 3 (`validateStubModuleExtensions`) can still be bypassed in a stub via `typealias MyInt = Int; extension MyInt { ... }` (Rule 1 non-opaque `==`, `.` masking, and sugar/protocol extensions fixed) | Open (partial) |
| [SI-22](#si-22-proofmerge-and-prooffiles-allow-authored-additions-to-neutralize-obligations) | **High** | Workspace / Proofs | Line-subsequence `ProofMerge` allows `requires false`, `if false { ... }` wrapping, `assume {:axiom} false`, and untracked `include`s; `check` does not run `dafny audit` | Open |
| [SI-23](#si-23-workspace-freshness-toctou-and-compiler-dependency-tracking-gaps) | **Medium** | Workspace / Freshness | `proofFiles` omitted from commit snapshots; partial-selection manifest drift; untracked `-Xcc`/`-resource-dir` flags; `regen` writes identical manifest as `check` | Open |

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

## 2. Closures, Arithmetic, Ranges, Strings, and Expression Lowering

### SI-05: Collection closures evaluate bodies in mathematical mode
- **Severity:** High
- **Code:** [`tools/src/dafny.swift:480-550`](../tools/src/dafny.swift), [`tools/src/transform.swift:392-453`](../tools/src/transform.swift)
- **Cause:** `.collectionClosure`, `.zipMap`, and `.dictionaryMerge` emit closure bodies with `execution: false` so Dafny `by method` lambda expressions stay syntactically equal to their pure `function` counterparts. Under `swiftChecked`, arithmetic overflow and runtime traps inside closure bodies (e.g. `xs.allSatisfy { $0 + 1 > $0 }`) are not checked. (`Array.firstIndex(of:)` target hoisting via `.letIn` is fixed.)

### SI-06: Direct expression lowering bypasses in `DafnyLowering`
- **Severity:** High
- **Code:** [`tools/src/transform.swift:374-375, 650-660`](../tools/src/transform.swift)
- **Cause:** `.matched` (`switch` expressions) and `while` `directCondition` call `context.expression(..., execution: true)` directly instead of lowering through `DafnyLowering`, bypassing statement-level assertions (`rangeMake`/`closedRangeMake` `lo <= hi`, `String.Index` bounds, `Int32` shift checks). (Signed fixed-width `%` overflow, `.errorErase` argument evaluation, constant-body closure receivers, and `BitShlInt` 64-bit upper bound are fixed.)

### SI-09: `Substring` `String.Index` aliasing on equal-content strings
- **Severity:** Medium
- **Code:** [`tools/src/dafny-support.swift`](../tools/src/dafny-support.swift), [`tools/src/expressions.swift`](../tools/src/expressions.swift)
- **Cause:** `SwiftTextIndex` identifies its owning string by character content (`source: string`) rather than buffer identity/offset, so an index from a `Substring` (whose Swift offset is relative to the base `String`) can pass `idx.source == copy` against an equal-content `String` or reassigned `Substring`.

### SI-11: `mathematical` mode disagrees with 64-bit failable initializers
- **Severity:** Medium
- **Code:** [`tools/src/config.swift:219`](../tools/src/config.swift), [`tools/src/dafny.swift:577, 599-603, 729-731, 742-744`](../tools/src/dafny.swift)
- **Cause:** In the default configured `integerModel = "mathematical"`, `Int(exactly: u)`, `Int(str)`, `Int(str, radix:)`, and `Int(u)` omit 64-bit bounds. Unlike ordinary arithmetic overflow, `Int(exactly: UInt64.max)!` and `Int("18446744073709551615")!` return `nil` in Swift (trapping on `!`), whereas Dafny proves them non-`nil`. (`BitShlInt` 64-bit upper bound was fixed in `b47e27c`.)

### SI-12: Evaluation order and duplicate evaluation edge cases
- **Severity:** Medium
- **Code:** [`tools/src/statements.swift:881-904, 1146-1345, 1464, 1508-1511`](../tools/src/statements.swift), [`tools/src/expressions.swift:649-663`](../tools/src/expressions.swift), [`tools/src/expressions-stdlib.swift:1076-1078`](../tools/src/expressions-stdlib.swift)
- **Cause:** `Swift.max` tie-breaking, `Data` `self.init(d)` `startIndex` reset, `a[idx] += v` single index evaluation, and `tupleSwitchExpression` single subject/element evaluation are now fixed (and `[UInt8] + dataSlice` was verified to yield `startIndex == 0` in Swift Foundation). Remaining lowering mismatches:
  1. **Duplicate evaluation:** nested `a[idx][k] = v`, nested `a[idx].append`/`insert`/`remove`/`removeFirst`/`formUnion`, and `Data.firstIndex(where:)`/`lastIndex(where:)` evaluate index or receiver expressions multiple times (observable with `T.random(in:)`).
  2. **Reversed evaluation order:** `a[999].reduce(try alwaysFail()) { ... }` and `Data[rangeVar]` evaluate the argument/range before the receiver, letting a throw mask a receiver out-of-bounds trap.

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

### SI-22: `ProofMerge` and `proofFiles` allow authored additions to neutralize obligations
- **Severity:** High
- **Code:** [`tools/src/workspace.swift:113-128, 506-523, 549-579`](../tools/src/workspace.swift)
- **Cause:** `ProofMerge.additions` verifies only that `.dfy.gen` lines appear as an ordered subsequence of `.dfy` with no `/*`/`*/` comments, and `verifyWorkspaceModule` runs only `dafny verify` (not `dafny audit`). Authored additions can still inject `requires false`, wrap generated statements in `if false { ... }`, add `assume {:axiom} false;`, or add untracked `include` directives.

### SI-23: Workspace freshness, TOCTOU, and compiler-dependency tracking gaps
- **Severity:** Medium
- **Code:** [`tools/src/workspace.swift:69-100, 267-293, 357-369, 454-461, 506-523, 713-724`](../tools/src/workspace.swift), [`tools/src/sourcekit.swift:111-116, 195-205`](../tools/src/sourcekit.swift)
- **Cause:**
  1. **`proofFiles` TOCTOU:** `proofFiles` are read and hashed in `planModule` but never added to `plan.snapshots` or `plan.writes`, so concurrent edits during `dafny verify` are not caught by `commitWorkspace`.
  2. **Partial-selection manifest drift:** running `check` or `regen` on one module of a multi-module `lemmaswift.toml` writes the new top-level `configurationHash` while preserving stale records for unselected modules.
  3. **Untracked compiler flags:** `dependencyURLs` omits `-resource-dir` and Clang `-Xcc` flags (`-include`, `-imacros`, `-iframework`, `-isystem`, `-iquote`, `-ivfsoverlay`) accepted by `sourcekit.swift`.
  4. **Rendering vs. verification conflation:** `regen` and `check --emit-only` write the same `proof-manifest.json` structure as a verified `check`; `lemmaswift freshness` certifies only rendering currency, not that Dafny proved the current files.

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
| `fix/soundness-audit` | **Principled soundness fixes (regression-locked by [`tools/test-soundness.sh`](../tools/test-soundness.sh), 39 checks):** Rejected `Data` in composite `Equatable`/`Hashable` contexts and normalized `Set<Data>`/`Dictionary<Data, V>` keys with `startIndex == 0` invariants (SI-02); rejected colliding file-scoped `typealias` definitions (SI-04); hoisted `Array.firstIndex(of:)` sequence and target via `.letIn`; checked signed fixed-width `%` overflow, `.errorErase` argument evaluation, and constant-body closure receivers in `execution` mode; `BitShlInt` 64-bit upper bound; `ParseAsciiUnsigned`/`ParseAsciiRadixUnsigned` rejecting `"-0"`; `Swift.max` tie-breaking; `Data` `self.init(d)` `startIndex` reset; single-evaluation compound assignment and `tupleSwitchExpression`; closed-range subscript `lo <= hi` check; receiver evaluation on `ClosedRange.isEmpty` and nested `Array.reserveCapacity`; leading-zero integer dictionary key normalization; `do`/`catch` inside `switch` `break` target fix; SE-0230 `try?` flattening and nested-throw rejection; trailing/statement annotations in function/init/local-func bodies; ghost-alias shadowing and `\old(localVar)` rejection; overwritten default property initializer evaluation (SI-15); `//@ extern` `inout`/`mutating`/`//@ pure` dropped-param/`-> Never`/unmatched-arg rejections; `stubModules` Rule 1 canonical `opaque(equatable)` `==`, `.` masking, and direct sugar/protocol extensions; `final`/`private` requirement on verified stateless class methods (SI-21); `uninitializedLocals` branch/loop restoration; `ensures validity(selfOut)` on `Data`-containing `mutating` methods; `--allow-warnings=false` on single-file `verifyDafny`. |
| `7908630` | `Foundation.Data` slice `startIndex` soundness, `dropFirst`, `.letIn` scoping, and Dafny reserved keyword `opened` escaping. |
| `4576b09` | Restoring `localTypes` across `.branch` and `.matched` arms in `DafnyLowering`. |
| `dd825f2` | Skipping automatic loop validity invariants for uninitialized definite-init locals. |
| `eee7e21` | Recursive `SwiftData` and collection validity invariants inside `Optional`, `Result`, tuples, and `struct` fields. |
| `021055b` | Added `IgnoredExternArgValidator` to reject basic trapping/mutating ignored `//@ extern` arguments (remaining gaps tracked in [SI-19](#si-19-remaining-extern-ignored-argument-validation-gaps)). |
| `a2dff8b` | Added `stubModules` isolation Rules 1 & 3 and manifest hashing (remaining bypasses tracked in [SI-20](#si-20-remaining-stubmodules-isolation-edge-cases)). |
