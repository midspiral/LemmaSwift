# Catalogue of Known Soundness Issues

> **Last audited:** commit `b47e27c` (`tools/src/`)  
> **Scope:** Cases where `swiftc` + LemmaSwift + Dafny accept a Swift program whose runtime behavior can trap or contradict the verified contract, or where a documented verification/isolation guardrail can be bypassed.  
> **Related:** [SUBSET.md](SUBSET.md), [SEMANTIC_TRANSLATION.md](SEMANTIC_TRANSLATION.md), [DESIGN_ARCHITECTURE.md](DESIGN_ARCHITECTURE.md)

Every open entry below is backed by exact file/line citations in [`tools/src/`](../tools/src/) and a concrete counterexample. Issues resolved on this branch (with regression coverage in [`tools/test-soundness.sh`](../tools/test-soundness.sh)) are recorded in [§8](#8-selected-resolved-soundness-issues). Documented trust boundaries (intentional axioms and profile premises) are listed separately in [§7](#7-documented-trust-and-scope-assumptions).

---

## Summary Table (Open Issues)

| ID | Severity | Area | Summary | Status |
| --- | --- | --- | --- | --- |
| [SI-01](#si-01-remaining-structural-equatablehashable-synthesis-gate-edge-cases) | **High** | Nominals / Equality | Remaining structural `Hashable` gate gaps: `#if`-wrapped extensions and protocol extensions overriding `hash(into:)` (`==` call sites fixed in `b47e27c`) | Open (partial) |
| [SI-03](#si-03-generic-t-equatable--t-hashable-constraint-conflation-and-spelling) | **Medium** | Generics | `Equatable` vs `Hashable` conflated into one set and recognized by syntax spelling (concrete call-site and nominal instantiation checks fixed in `b47e27c`) | Open (partial) |
| [SI-04](#si-04-private-typealias-collision-across-module-files) | **High** | Nominals / Types | `NominalCatalog.typeAliases` silently overwrites colliding file-scoped `private typealias` definitions across files | Open |
| [SI-05](#si-05-arrayfirstindexof-does-not-hoist-target-out-of-collection-closure) | **High** | Closures / Checked Ints | `Array.firstIndex(of: target)` embeds `target` inside `.collectionClosure` without `.letIn` hoisting, skipping overflow on empty arrays (closure bodies fixed in `b47e27c`) | Open (partial) |
| [SI-06](#si-06-remaining-direct-expression-lowering-bypasses-in-dafnylowering) | **High** | Lowering / `swiftChecked` | `Int32.min % -1` / `Int64.min % -1`, `.errorErase` dropping subexpressions, `.matched` `switch` expressions, and constant-body closures in `while` `directCondition` (`BitShlInt` and `while` range/index/shift checks fixed in `b47e27c`) | Open (partial) |
| [SI-11](#si-11-mathematical-mode-disagrees-with-64-bit-failable-initializers) | **Medium** | Integer Model | Default `mathematical` mode omits 64-bit bounds on `Int(exactly:)`, `Int(str)`, `Int(str, radix:)`, and `Int(u)`, verifying unsound `!` unwraps (`BitShlInt` fixed in `b47e27c`) | Open (partial) |
| [SI-12](#si-12-evaluation-order-duplicate-evaluation-and-data-startindex-edge-cases) | **Medium** | Lowering | Duplicate/reversed evaluation in compound/nested mutations, `reduce`, `Data[range]`, `Data.firstIndex`/`lastIndex`, `tupleSwitchExpression`; `Data` `self.init(d)` / `[UInt8] + dataSlice` (`Swift.max` tie-breaking fixed in `b47e27c`) | Open (partial) |
| [SI-15](#si-15-trapping-stored-property-default-initializers-skipped-when-overwritten) | **Medium** | Initializers | Default `var a = expr` initializers are skipped in verified `init` if later overwritten, hiding traps in `expr` | Open |
| [SI-18](#si-18-specification-dialect-and-nested-local-function-edge-cases) | **Low** | Specifications | `undefined` unconditionally rewrites to `nil`; `requires`/`ensures` annotations on nested local `func` ignored (`\old(localVar)` and local-func trailing `assert` fixed in `b47e27c`) | Open (partial) |
| [SI-19](#si-19-remaining-extern-ignored-argument-validation-gaps) | **Medium** | `//@ extern` | `IgnoredExternArgValidator` still permits `PostfixOperatorExprSyntax`, trapping `MemberAccessExprSyntax`, string interpolation, and trapping default args (`inout`, `//@ pure` dropped params, `as!`, prefix ops, dict literals, `..<`/`...`, and unmatched args fixed in `b47e27c`) | Open (partial) |
| [SI-20](#si-20-remaining-stubmodules-isolation-edge-cases) | **High** | `stubModules` | Rule 1 still allows a stub-defined `==`/`!=` on non-stub app types; Rule 3 can be bypassed via stub `typealias` extensions (unqualified `displayType`, nested-opaque `.` masking, and sugar/protocol extensions fixed in `b47e27c`) | Open (partial) |
| [SI-21](#si-21-non-final-verified-methods-on-extern-opaque-classes-allow-override-dispatch) | **High** | Opaque Types / Classes | Non-`final` verified instance methods on fieldless / `//@ extern opaque` classes lower as static calls, ignoring subclass `override` dispatch | Open |
| [SI-22](#si-22-proofmerge-and-prooffiles-allow-authored-additions-to-neutralize-obligations) | **High** | Workspace / Proofs | Line-subsequence `ProofMerge` allows `requires false`, `if false { ... }` wrapping, `assume {:axiom} false`, and untracked `include`s; `check` does not run `dafny audit` | Open |
| [SI-23](#si-23-workspace-freshness-toctou-and-compiler-dependency-tracking-gaps) | **Medium** | Workspace / Freshness | `proofFiles` omitted from commit snapshots; partial-selection manifest drift; untracked `-Xcc`/`-resource-dir` flags; `regen` writes identical manifest as `check` | Open |

---

## 1. Type System, Equality, Hashability, and Generics

### SI-01: Remaining structural `Equatable`/`Hashable` synthesis gate edge cases
- **Severity:** High
- **Code:** [`tools/src/nominals.swift:129-139, 158-191, 445-479, 532-549`](../tools/src/nominals.swift)
- **Cause:** Commit `b47e27c` tightened `equalityExpression` to require `opBinding.moduleName == "Swift" || opBinding.isSynthesized` (blocking free top-level `func ==`/`!=` and `typealias`-extension `==` at equality sites). However, `NominalCatalog` / `nominalShape` still miss two paths that can supply a custom `hash(into:)` witness for `Set`/`Dictionary`:
  1. **Top-level `#if`-wrapped extensions** (`nominals.swift:158-190`): `NominalCatalog.init` skips `IfConfigDeclSyntax`.
  2. **Protocol extensions on allowlisted protocols** (`nominals.swift:470-471`): e.g. `extension Hashable where Self: Identifiable { func hash(into:) ... }` overrides compiler synthesis in Swift while `hashabilityReason` remains `nil`.

### SI-03: Generic `T: Equatable` / `T: Hashable` constraint conflation and spelling
- **Severity:** Medium
- **Code:** [`tools/src/nominals.swift:72-94`](../tools/src/nominals.swift), [`tools/src/extract.swift:48-54`](../tools/src/extract.swift), [`tools/src/types.swift:442-443, 453`](../tools/src/types.swift)
- **Cause:** Commit `b47e27c` added concrete call-site (`checkGenericEquatableBounds`) and nominal-instantiation (`NominalModels.reference`) validation for `Equatable`/`Hashable` type arguments. Remaining gaps:
  1. `Equatable` and `Hashable` generic bounds are recognized by raw syntax spelling (`"Equatable"`, `"Hashable"`) without verifying `symbol.moduleName == "Swift"`.
  2. Both constraints are stored in a single `equatableGenerics` set, so `T: Hashable` is checked with `supportsEquality` rather than `supportsHashability` (relevant for `opaque(equatable)` types).

### SI-04: `private typealias` collision across module files
- **Severity:** High
- **Code:** [`tools/src/nominals.swift:153, 304-332`](../tools/src/nominals.swift), [`tools/src/types.swift:42-50`](../tools/src/types.swift)
- **Cause:** `NominalCatalog.typeAliases` is keyed by `"\(ownerModule).\(alias.name.text)"` (not file or USR). When two files in the same module (including `compilationSources`) define `private typealias Small = UInt8` and `private typealias Small = Int64`, the second silently overwrites the first; SourceKit retains `Mod.Small`, causing the first file's `UInt8` arithmetic to be modeled as `Int64`.

---

## 2. Closures, Arithmetic, Ranges, Strings, and Expression Lowering

### SI-05: `Array.firstIndex(of:)` does not hoist `target` out of collection closure
- **Severity:** High
- **Code:** [`tools/src/expressions-stdlib.swift:294-312`](../tools/src/expressions-stdlib.swift)
- **Cause:** Commit `b47e27c` added quantified `swiftChecked` safety assertions for `.collectionClosure`, `.zipMap`, and `.dictionaryMerge` in `transform.swift`. However, `Array.firstIndex(of: target)` still embeds `target` directly inside `.collectionClosure(.firstIndexWhere, ...)` without hoisting `target` via `.letIn`. When `xs` is empty (`[]`), the quantified `0 <= i < |xs|` assertion is vacuously true, so `xs.firstIndex(of: Int.max + 1)` still skips the overflow check on `target`.
- **Counterexample (under `swiftChecked`):**
  ```swift
  //@ verify
  //@ ensures \result == nil
  func overflowTarget() -> Int? {
    let xs: [Int] = []
    return xs.firstIndex(of: Int.max + 1) // Verifies nil; traps immediately in Swift
  }
  ```

### SI-06: Remaining direct expression lowering bypasses in `DafnyLowering`
- **Severity:** High
- **Code:** [`tools/src/transform.swift:355-356, 637`](../tools/src/transform.swift), [`tools/src/dafny.swift:365-368, 459-469, 571-572`](../tools/src/dafny.swift)
- **Cause:** Commit `b47e27c` guarded `while` `directCondition` for ranges, `String.Index`, and `Int32` shifts, and added `requires a * Pow2(s) <= Int.max` to `BitShlInt`. Remaining gaps when `DafnyContext.expression(..., execution: true)` runs directly (in `.matched` `switch` expressions or `while` `directCondition`):
  1. **Missed `Int32.min % -1` / `Int64.min % -1` trap:** `dafny.swift:365-368` emits `AsSwiftInt32(JSRem(a, b))`, which evaluates to `0` (in range) instead of checking `!(a == min && b == -1)`.
  2. **Dropped `errorErase` subexpression:** `dafny.swift:571-572` emits bare `AnyError` when `execution == true`, discarding trapping subexpressions inside the erased error.
  3. **`.matched` (`switch` expression) bypass:** `transform.swift:355-356` still delegates `.matched` directly to `context.expression(..., execution: true)`.
  4. **Constant-body closure receiver drop:** `dafny.swift:459-469` lowers `m[999].allSatisfy { _ in true }` to `"true"` without evaluating `m[999]` if reached via `directCondition` / `.matched`.

### SI-11: `mathematical` mode disagrees with 64-bit failable initializers
- **Severity:** Medium
- **Code:** [`tools/src/config.swift:219`](../tools/src/config.swift), [`tools/src/dafny.swift:577, 599-603, 729-731, 742-744`](../tools/src/dafny.swift)
- **Cause:** In the default configured `integerModel = "mathematical"`, `Int(exactly: u)`, `Int(str)`, `Int(str, radix:)`, and `Int(u)` omit 64-bit bounds. Unlike ordinary arithmetic overflow, `Int(exactly: UInt64.max)!` and `Int("18446744073709551615")!` return `nil` in Swift (trapping on `!`), whereas Dafny proves them non-`nil`. (`BitShlInt` 64-bit upper bound was fixed in `b47e27c`.)

### SI-12: Evaluation order, duplicate evaluation, and `Data` `startIndex` edge cases
- **Severity:** Medium
- **Code:** [`tools/src/statements.swift:274-275, 881-904, 929-947, 1146-1345, 1464, 1508-1511`](../tools/src/statements.swift), [`tools/src/expressions.swift:649-663, 1423-1425`](../tools/src/expressions.swift), [`tools/src/expressions-stdlib.swift:1076-1078`](../tools/src/expressions-stdlib.swift), [`tools/src/statements-switch.swift:342-361, 381-407`](../tools/src/statements-switch.swift)
- **Cause:** (`Swift.max` tie-breaking was fixed in `b47e27c`.) Remaining lowering mismatches:
  1. **Duplicate evaluation:** `a[idx] += v`, nested `a[idx][k] = v`, nested `a[idx].append`/`insert`/`remove`/`removeFirst`/`formUnion`, `Data.firstIndex(where:)`/`lastIndex(where:)`, and `tupleSwitchExpression` evaluate index or receiver expressions multiple times (observable with `T.random(in:)`).
  2. **Reversed evaluation order:** `a[999].reduce(try alwaysFail()) { ... }` and `Data[rangeVar]` evaluate the argument/range before the receiver, letting a throw mask a receiver out-of-bounds trap.
  3. **`Data` `startIndex` edge cases:** `self.init(d)` inside `extension Data` preserves `d.startIndex` instead of resetting to `0` (`Data.init(_:)`), and `[UInt8] + dataSlice` resets `startIndex` to `0` whereas Swift's `RangeReplaceableCollection.+` preserves `dataSlice.startIndex`.

---

## 3. Control Flow, Initialization, and Error Handling

### SI-15: Trapping stored-property default initializers skipped when overwritten
- **Severity:** Medium
- **Code:** [`tools/src/resolve.swift:800-846, 853-872`](../tools/src/resolve.swift)
- **Cause:** In Swift, `var a: Int = expr` evaluates `expr` on entry to every non-delegating `init` even if the `init` body later assigns `self.a = 20`. `lowerInitializerBody` only translates `shapeField.initializer` when `assigned[field.id] == nil`, skipping any trap inside `expr`.

---

## 4. Annotations, Specifications, and Ghost State

### SI-18: Specification dialect and nested local function edge cases
- **Severity:** Low
- **Code:** [`tools/src/spec.swift:164-167`](../tools/src/spec.swift), [`tools/src/annotations.swift:170-188`](../tools/src/annotations.swift), [`tools/src/statements.swift:1351-1419`](../tools/src/statements.swift)
- **Cause:** (`\old(localVar)` and trailing `//@ assert` on local functions were fixed in `b47e27c`.) Remaining edge cases:
  1. `SpecificationRewriter` unconditionally rewrites any identifier named `undefined` to `nil` (and `===`/`!==` to `==`/`!=`), even when a real parameter/local is named `undefined`.
  2. Declaration-level annotations (`requires`/`ensures`/`decreases`) on nested local `func` declarations are consumed by `AnnotationScanner` and ignored by `registerLocalFunction`.
  3. Trailing `//@ assert` on verified computed-property getters is still skipped (`resolve.swift:273`).

---

## 5. Trust Boundaries (`//@ extern`, `stubModules`, Opaque Classes)

### SI-19: Remaining `extern` ignored-argument validation gaps
- **Severity:** Medium
- **Code:** [`tools/src/expressions-stdlib.swift:1187-1240`](../tools/src/expressions-stdlib.swift)
- **Cause:** Commit `b47e27c` rejected `inout` on `//@ extern`, `//@ extern //@ pure` with omitted/defaulted params, `//@ extern //@ pure -> Never`, `mutating //@ extern`, unmatched trailing args, and added `InOutExprSyntax`, `AsExprSyntax`, `DictionaryExprSyntax`, `PrefixOperatorExprSyntax`, and `..<`/`...` to `IgnoredExternArgValidator`. Still unchecked in ignored diagnostic arguments: `PostfixOperatorExprSyntax`, trapping `MemberAccessExprSyntax` computed properties, string interpolation (`CustomStringConvertible.description`), IUO coercions, and omitted trapping default arguments (`= fatalError()`).

### SI-20: Remaining `stubModules` isolation edge cases
- **Severity:** High
- **Code:** [`tools/src/resolve.swift:925-1035`](../tools/src/resolve.swift)
- **Cause:** Commit `b47e27c` fixed `maskAllowedOpaqueSpellings` `.` boundaries, checked canonical `session.type` on `==`/`!=`, and added sugared `[T]`/`[K: V]`/`T?` and common stdlib protocol extensions to Rule 3. Remaining bypasses:
  1. **Rule 1 (`isAllowedStubSymbol`):** still exempts a stub-defined `==`/`!=` whose canonical type does not mention a stub module name (e.g., a stub extending an application type with custom `==`); it should require the operands to actually be an allowed `opaque(equatable)` type.
  2. **Rule 3 (`validateStubModuleExtensions`):** can still be bypassed in a stub by extending a stub-local `typealias` (`public typealias MyInt = Int; extension MyInt { ... }`).

### SI-21: Non-`final` verified methods on `extern opaque` classes allow `override` dispatch
- **Severity:** High
- **Code:** [`tools/src/extract.swift:221-229, 248-283`](../tools/src/extract.swift), [`tools/src/resolve.swift:82, 371-377`](../tools/src/resolve.swift)
- **Cause:** `isStatelessClassMethod` admits `//@ verify` on non-`static`, non-`final` instance methods of fieldless classes (including `//@ extern opaque` classes) and binds calls statically to `Base_method`. A subclass `override` dynamically dispatches a different implementation at runtime, violating verified postconditions.

---

## 6. Workspaces, Proof Merging, and Manifest Freshness

### SI-22: `ProofMerge` and `proofFiles` allow authored additions to neutralize obligations
- **Severity:** High
- **Code:** [`tools/src/workspace.swift:113-128, 506-523, 549-579`](../tools/src/workspace.swift)
- **Cause:** `ProofMerge.additions` verifies only that `.dfy.gen` lines appear as an ordered subsequence of `.dfy` with no `/*`/`*/` comments, and `verifyWorkspaceModule` runs only `dafny verify` (not `dafny audit`). Authored additions can still defeat verification while passing `lemmaswift check` and `lemmaswift freshness`:
  1. Injecting `requires false` on a generated `method` (verifies vacuously with **zero** `dafny audit` findings).
  2. Wrapping the generated body inside `if false { ... }` and assigning any result afterward (**zero** `dafny audit` findings).
  3. Injecting `assume {:axiom} false;` (passes `allow-warnings = false`; caught only if `dafny audit` is run separately).
  4. Adding `include "/abs/path/external.dfy"` in `.dfy` or `proofFiles`, loading external Dafny files untracked by `proof-manifest.json`.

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
| `b47e27c` | **SI-02:** Rejected `Data` in composite `Equatable`/`Hashable` contexts (preserving `Result<Data, E> == .failure(e)`) and normalized `Set<Data>`/`Dictionary<Data, V>` keys to `MakeSwiftData(k.bytes, 0)` with `startIndex == 0` invariants. |
| `b47e27c` | **SI-07, SI-08, SI-09, SI-10:** Closed-range subscript `lo <= hi` check; receiver evaluation on `ClosedRange.isEmpty` and nested `Array.reserveCapacity`; same-owner/same-generation `Substring` `String.Index` tracking; leading-zero integer literal key normalization in dictionary literals. |
| `b47e27c` | **SI-13, SI-14, SI-16, SI-17:** Fixed `do`/`catch` inside `switch` redirecting `break` to enclosing loops; fixed SE-0230 `try?` flattening on mutating methods and blocked nested throwing calls inside `try?`; wired trailing/statement annotations into function, `guard`, local-func, and initializer bodies; stopped ghost alias remapping from hijacking shadowing Swift locals. |
| `b47e27c` | **SI-01/03/05/06/12/18/19/20 (core fixes) & additional bugs:** Quantified `swiftChecked` closure safety assertions; `while` `directCondition` range/index/`Int32`-shift guards; `BitShlInt` 64-bit upper bound; `ParseAsciiUnsigned`/`ParseAsciiRadixUnsigned` rejecting `"-0"`; `Swift.max` tie-breaking; `failableInitCall` / `enumRawValueAccess` synthesized-only checks; generic `Equatable` call/nominal validation and `Set`/`Dictionary` key validation; top-level/`typealias` `==` rejection; `\old(localVar)` rejection; `//@ extern` `inout`, `mutating`, `//@ pure` dropped-param, and `//@ pure -> Never` rejections; unconstrained `extension Class`/`Protocol` rejection; `stubModules` canonical `==`, `.` masking, and sugar/protocol extension fixes; local-func `implicitCatchError` reset; `IfExprSyntax` shorthand `if let` lookup; `uninitializedLocals` branch/loop restoration; `ensures validity(selfOut)` on `mutating` methods; `--allow-warnings=false` on single-file `verifyDafny`. |
| `7908630` | `Foundation.Data` slice `startIndex` soundness, `dropFirst`, `.letIn` scoping, and Dafny reserved keyword `opened` escaping. |
| `4576b09` | Restoring `localTypes` across `.branch` and `.matched` arms in `DafnyLowering`. |
| `dd825f2` | Skipping automatic loop validity invariants for uninitialized definite-init locals. |
| `eee7e21` | Recursive `SwiftData` and collection validity invariants inside `Optional`, `Result`, tuples, and `struct` fields. |
| `021055b` | Added `IgnoredExternArgValidator` to reject basic trapping/mutating ignored `//@ extern` arguments (remaining gaps tracked in [SI-19](#si-19-remaining-extern-ignored-argument-validation-gaps)). |
| `a2dff8b` | Added `stubModules` isolation Rules 1 & 3 and manifest hashing (remaining bypasses tracked in [SI-20](#si-20-remaining-stubmodules-isolation-edge-cases)). |
