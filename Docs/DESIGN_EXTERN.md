# Design: `//@ extern` Boundaries, Ignored Parameters, and Soundness (`SI-19`, `SI-34`, `EN-07`)

> **Status:** Partially Implemented (`SI-19` & `SI-34` shipped via Alternative 2 compiler-checked allowlist; `EN-07` & Alternative 3/4 explicit opt-in remain open)  
> **Related Issues:** [`SI-19`](ISSUES.md#8-selected-resolved-soundness-issues) *(resolved)*, [`SI-34`](ISSUES.md#8-selected-resolved-soundness-issues) *(resolved)*, [`EN-07`](ISSUES.md#en-07-ignored-diagnostic-reason-string-on-extern-error-factory-static-funcs) *(open)*  
> **Related Docs:** [DESIGN_OPAQUE_TYPES.md](DESIGN_OPAQUE_TYPES.md), [DESIGN_STUB_MODULES.md](DESIGN_STUB_MODULES.md), [DESIGN_BROWNFIELD_IOS.md](DESIGN_BROWNFIELD_IOS.md), [SUBSET.md](SUBSET.md)  
> **Current Implementation:** [`tools/src/Compiler/annotations.swift`](../tools/src/Compiler/annotations.swift), [`tools/src/Frontend/extract.swift`](../tools/src/Frontend/extract.swift), [`tools/src/Frontend/resolve.swift`](../tools/src/Frontend/resolve.swift), [`tools/src/Frontend/expressions-stdlib.swift`](../tools/src/Frontend/expressions-stdlib.swift), [`tools/src/Core/dafny.swift`](../tools/src/Core/dafny.swift)

> [!IMPORTANT]
> **Current Shipped Design vs. History:**
> - **Shipped today (Alternative 2):** `SI-19` and `SI-34` are closed by the compiler-backed allowlist in `validateIgnoredExternArgument` / `isSafeInterpolatedExpression` ([`expressions-stdlib.swift:1318-1523`](../tools/src/Frontend/expressions-stdlib.swift#L1318-L1523)) and `isSafeOmittedExternDefault` ([`resolve.swift:1405-1451`](../tools/src/Frontend/resolve.swift#L1405-L1451)); regular defaulted modeled parameters lower their default expression into Dafny when omitted ([`expressions-stdlib.swift:397-404`](../tools/src/Frontend/expressions-stdlib.swift#L397-L404)).
> - **Still open (`EN-07`):** Implicit parameter-dropping heuristics remain in place, and `annotations.swift:142-145` still accepts only bare `//@ extern` or `opaque(...)` — so **Alternative 3 + Alternative 4** (§6) remains the recommended long-term cleanup for explicit opt-in and error-factory `static func` parity.
> - **Preserved history below:** §4.1 retains the original `IgnoredExternArgValidator` soundness failures (`Bomb` example) that motivated `SI-19`/`SI-34`; §5–§6 retain all six evaluated alternatives and the Alternative 3 + 4 recommendation.

---

## 1. Purpose

`//@ extern` is LemmaSwift's explicit, `dafny audit`-visible mechanism for introducing trusted external declarations into verified Swift code. Over the course of brownfield iOS and Swift-library case studies (`Signal-iOS`, `swift-certificates`, `swift-http-types`, `duckduckgo-apple-browsers`, `KeePassium`, `bitwarden-ios`), `//@ extern` has grown beyond simple foreign function contracts to also absorb:

- opaque external types (`//@ extern opaque(...)`),
- logging and assertion helpers with `@autoclosure` messages and `#file`/`#line` defaults,
- unreachable crash functions (`-> Never` with `//@ requires false`), and
- `Error` initializers carrying unmodeled diagnostic `reason: String` parameters.

This document records **exact current behavior** in `tools/src/`, surveys **empirical usage** across the test suite and case studies, explains **why the current parameter-dropping and validation rules feel ad-hoc and leave soundness gaps (`SI-19`) and ergonomic asymmetries (`EN-07`)**, and evaluates **six concrete design alternatives**.

---

## 2. Current Status in `tools/src/`

### 2.1 Declaration Surfaces Supported Today

| Swift Declaration | Annotations | Dafny Emission (`dafny.swift:1409-1424`) | `dafny audit` Finding |
| --- | --- | --- | --- |
| Free / static / instance `func` | `//@ extern` | `method {:axiom}` (impure, nondeterministic across calls) | Yes |
| Free / static / instance `func` | `//@ extern` + `//@ pure` | `function {:axiom}` (deterministic; callable in specs) | Yes |
| `func ... -> Never` (non-throwing) | `//@ extern` (forbids `//@ pure`) | `method {:axiom}` with `ensures false` | Yes |
| Computed property / `static let` / `static var` | `//@ extern` (+ optional `//@ pure`) | `method {:axiom}` (impure) or `function {:axiom}` (`//@ pure`) | Yes |
| Non-failable `Error` `init` | `//@ extern` | `method {:axiom}` returning `SwiftAnyError` (`.anyError`) | Yes |
| Type or empty `extension T {}` | `//@ extern opaque[(equatable\|hashable)]` | `type {:axiom} T(!new)` / `T(==, !new)` (see [DESIGN_OPAQUE_TYPES.md](DESIGN_OPAQUE_TYPES.md)) | Yes |

Explicitly rejected combinations today:
- `//@ extern` + `//@ verify`, `//@ extern` + `//@ opaque`, `//@ extern` + `//@ assume_final`, `//@ extern` + `mutating`, `//@ extern` + `inout` parameters.
- `//@ extern` + `//@ pure` returning `Never` (would introduce an inconsistent global function axiom).
- `//@ extern` + `//@ pure` with any omitted/unmodeled parameter (rejected at `resolve.swift:483-485`, because a pure function's result could depend on an omitted argument).
- Failable `//@ extern init?` (`resolve.swift:586-588`).
- Unmatched arguments at an `//@ extern` call site (`expressions-stdlib.swift:414-416`).

### 2.2 When Parameters Are Silently Dropped (`isModeled = false`)

On any `//@ extern` function or `//@ extern` error initializer (`classifyExternParameter` in `resolve.swift`), each parameter is classified as `isModeled: true` (included in the Dafny signature and lowered at call sites) or `isModeled: false` (dropped from the Dafny signature and skipped at call sites).

A parameter is currently marked **`isModeled = false`** whenever **any** of the following holds:

1. **It has a Swift source-location macro default** (`#file`, `#fileID`, `#filePath`, `#function`, `#line`, `#column`). Regular modeled parameters with defaults (e.g., `max: Int = 100`) stay modeled (`isModeled = true`) and lower their default expression when omitted at call sites.
2. **It has a parameter or type attribute** (`!parameter.attributes.isEmpty || parameter.type.is(AttributedTypeSyntax.self)`, e.g. `@autoclosure () -> String`) or is unnamed (`_`).
3. **Its Swift type has no verification model** (`verificationType(...)` fails, e.g. `StaticString`, closures, unmodeled structs/classes).
4. **Error-initializer `String` special case**: on a `//@ extern init` that has **no** `//@ requires` or `//@ ensures` clauses, any `String` parameter (`mapped == .text`) is also marked `isModeled = false`.

### 2.3 Call-Site Handling and Compiler-Checked Allowlist (`SI-19`, `SI-34`)

At call sites (`externCallArguments` in [`expressions-stdlib.swift`](../tools/src/Frontend/expressions-stdlib.swift)):
- Modeled arguments (`spec.isModeled == true`) are translated normally via `expression(supplied.expression, expected:)` (or via `defTranslator.expression(defaultExpr, expected:)` when omitted), enforcing all overflow/bounds/division/evaluation checks in Dafny.
- Omitted arguments for `spec.isModeled == false` parameters are accepted **only** when their default expression passes `isSafeOmittedExternDefault(...)` (`resolve.swift:1405-1451`: source-location macros on `Swift.String`/`StaticString`/stdlib ints, plain non-interpolated literals on built-in stdlib types including `Double`/`Float`/`Substring` and signed numeric literals, `nil` on `Swift.Optional`, or empty `[]`/`[:]` on stdlib collections — rejecting trapping expressions and custom `ExpressibleBy*Literal` conformances fail-closed).
- Supplied arguments for `spec.isModeled == false` parameters are **not** lowered to Dafny; instead they are checked by the **compiler-backed allowlist** in [`expressions-stdlib.swift:1318-1523`](../tools/src/Frontend/expressions-stdlib.swift) (`validateIgnoredExternArgument`, `validateIgnoredExternExpr`, `isSafeIgnoredProperty`, `isSafeInterpolatedExpression`), which replaced the earlier `IgnoredExternArgValidator` blocklist and closed `SI-19` and `SI-34` (rejecting trapping computed properties, custom postfix operators, IUO unwraps, `TextOutputStreamable` interpolation, and unverified `CustomStringConvertible`/`CustomDebugStringConvertible` `description`/`debugDescription` getters).

---

## 3. Empirical Audit of Real `//@ extern` Usages

Surveying all `//@ extern` annotations across `LemmaSwift/tools` and the real-world case-study workspaces shows ~100 declarations falling into **four clean clusters**:

| Cluster | Count (approx.) | Representative Real Examples | Uses Ignored Params? |
| --- | :---: | --- | :---: |
| **1. Foreign functions, properties, constants** | ~45 | `WireGuardCrypto.hash(_:)`, `WireGuardCrypto.mac(key:data:)`, `PaddingBucket.blockLength`, `HTTPFieldName.isPseudo`, `HTTPResponse.legalizingReasonPhrase(_:)`, `BusinessModel.type`, `String.isAsciiDigitsOnly`, `Extensions.subjectKeyIdentifier` | **No** (all params modeled) |
| **2. Opaque external types** | ~30 | `LibSignalClient.Aci`, `ServiceId`, `IdentityKey`, `SSKProtoAttachmentPointer`, `ASN1ObjectIdentifier`, `AlgorithmIdentifier`, `Certificate`, `Foundation.Date` | N/A (type declarations) |
| **3. Logging, assertions, unreachable crashes** | ~15 | `Logger.warn(_: @autoclosure () -> String, file: String = #fileID, function: String = #function, line: Int = #line)`, `owsFailDebug(...)`, `owsFail(...) -> Never` (`//@ requires false`), `appPrecondition(_:_:line:)` | **Yes** (`@autoclosure` message + `#fileID`/`#function`/`#line` defaults) |
| **4. Error initializers & factories** | ~5 | `OWSGenericError.init(_ description: String)` (`Signal-iOS`), plus blocked `CertificateError.duplicateOID(reason:)` / `ASN1Error.invalidASN1Object(reason:)` (`EN-07`) | **Yes** (interpolated `reason:` / `description:` strings) |

**Key empirical takeaway:** Not a single real foreign computation (Cluster 1) needs silent parameter dropping. Every real dropped parameter in the wild is either:
- a Swift compiler source-location default (`#file`, `#fileID`, `#filePath`, `#line`, `#column`, `#function`),
- a lazy `@autoclosure () -> String` log/assert/crash message, or
- an error diagnostic string (`reason:` / `description:`).

---

## 4. What Is Odd / Broken in the Current Design

### 4.1 Historical Soundness Gaps (`SI-19`, `SI-34` — Closed by Shipped Alternative 2)

Because dropped arguments are still **eagerly evaluated by Swift at the call site** inside the `//@ verify` caller before entering the `//@ extern` callee, any trap or mutation in a dropped argument violates verification soundness while staying invisible to Dafny. The original motivating failure mode against the earlier `IgnoredExternArgValidator` syntactic blocklist was:

```swift
struct Bomb {
  var label: String { fatalError("boom") }  // computed property, not a FunctionCallExprSyntax
}

struct MyError: Error {
  //@ extern
  init(code: Int, reason: String) {}        // `reason` dropped by rule #4 (contractless String)
}

//@ verify
func check(_ b: Bomb) throws(MyError) -> Int {
  throw MyError(code: 1, reason: b.label)   // Earlier blocklist missed this; now rejected fail-closed!
}
```

The earlier syntactic blocklist missed five distinct Swift mechanisms — **all five are now closed** by `validateIgnoredExternArgument` / `isSafeInterpolatedExpression` (`expressions-stdlib.swift:1318-1523`) and `isSafeOmittedExternDefault` (`resolve.swift:1405-1451`):
1. ~~**Trapping computed properties** (`b.label` is a `MemberAccessExprSyntax`)~~ — **Resolved (`SI-19`):** resolved via compiler symbols & `isSafeIgnoredProperty`, rejecting arbitrary computed properties.
2. ~~**String interpolation** (`"bad \(b)"` calls `CustomStringConvertible.description`, which executes arbitrary Swift code and can trap or mutate)~~ — **Resolved (`SI-19`, `SI-34`):** rejects `TextOutputStreamable` and admits only stdlib primitives or verified-total `description`/`debugDescription` getters.
3. ~~**Custom postfix operators** (`PostfixOperatorExprSyntax` invokes arbitrary `postfix func`)~~ — **Resolved (`SI-19`):** allowlist rejects `PostfixOperatorExprSyntax`.
4. ~~**Implicitly unwrapped optionals (IUO)** (passing a `nil` `String!` to a `String` parameter traps via implicit force-unwrap)~~ — **Resolved (`SI-19`):** rejects IUO coercions.
5. ~~**Omitted trapping default arguments**~~ — **Resolved:** modeled defaulted params are lowered in Dafny, and ignored omitted defaults are restricted to a strict stdlib-typed constant allowlist (`isSafeOmittedExternDefault`).

### 4.2 Design Inconsistencies & Surprises

Even setting `SI-19` aside, the remaining implicit-dropping rules are hard to explain or predict:
- ~~**Default value erases modeled parameters**~~ *(Fixed: `//@ extern func clamp(_ x: Int, max: Int = 100) -> Int` now keeps `max` modeled and lowers `100` when omitted, including under `//@ pure`.)*
- **Contract-dependent parameter dropping:** On `//@ extern init(code: Int, reason: String)`, `reason` is dropped when there are no contracts, but suddenly becomes modeled (and breaks interpolated strings) the moment a user adds `//@ requires code >= 0`.
- **Asymmetry between `init` and `static func` (`EN-07`):** `OWSGenericError("bad \(x)")` works via rule #4, whereas `CertificateError.duplicateOID(reason: "bad \(x)")` fails because `signature(...)` does not have rule #4.
- **Unmodeled parameter types disappear silently:** Writing `//@ extern func process(_ x: Int, ctx: SomeUnmodeledStruct) -> Int` silently erases `ctx` instead of telling the user to declare `SomeUnmodeledStruct` as `//@ extern opaque` or explicitly ignore it.
- **Lazy vs. eager conflation:** On `owsFail(_ message: @autoclosure () -> String)` with `//@ requires false`, Swift *never* evaluates `message` on any reachable path; yet `IgnoredExternArgValidator` treats it identically to an eager `reason: String` parameter on an error initializer.

---

## 5. Design Alternatives

### Summary Comparison

| Alternative | Soundness (`SI-19`) | Fixes `EN-07`? | Eliminates Hidden Dropping? | Brownfield Ergonomics | Implementation Size |
| --- | --- | :---: | :---: | --- | --- |
| **A1. Strict FFI Only (Zero Dropped Params)** | Strong (by construction) | No | **Yes** | Poor for `Logger.warn` / `reason: "\(x)"` | Small |
| **A2. Keep Implicit Dropping, Flip Validator to Allowlist** *(Shipped)* | Strong (compiler-checked allowlist + default check) | Only if rule #4 copied to `static func` | No (heuristics remain) | High (zero fixture churn) | Small–Medium |
| **A3. Explicit Parameter Opt-In (`//@ extern(ignore: ...)`) + Allowlist** | Strong | **Yes** (uniform for `func`/`init`) | **Yes** | Medium–High (explicit annotations on ~15 extern decls) | Medium |
| **A4. Evaluate & Discard Modeled Args/Interpolations + Explicit Opt-In** | **Strongest** (checks real expressions like `"\(a[i])"`) | **Yes** | **Yes** | **Very High** (bounds-checked interpolation & defaults work!) | Medium |
| **A5. Expand §7 Trust Boundary (Document Dropped Args as Trusted)** | Weak (call-site traps unverified) | Only if heuristic extended | No | High | Tiny (docs only) |
| **A6. Split `//@ extern` (Strict FFI) vs. `//@ extern diagnostic` (Sinks)** | Strong (with A2 or A4 on sinks) | **Yes** | **Yes** | High (matches the 4 empirical clusters cleanly) | Medium |

---

### Alternative 1: Strict FFI Only (Zero Dropped Parameters)

**Idea:** `//@ extern` is strictly a typed FFI boundary. Every parameter must have a modeled `VerificationType` and is lowered into Dafny at every call site. The **only** exception is omitting a compiler magic source-location default (`#file`, `#fileID`, `#filePath`, `#line`, `#column`, `#function`), which is guaranteed constant and trap-free.

- Delete `IgnoredExternArgValidator`, rule #1 (general default dropping), rule #3 (unmodeled-type dropping), and rule #4 (error-`init` `String` dropping).
- Any unmodeled type passed to an `//@ extern` function must be declared `//@ extern opaque(...)`.
- Plain string literals (`owsFailDebug("unreachable")`) work directly as `SwiftText`.

**Trade-offs:**
- (+) Simplest possible mental model; zero blocklist/allowlist code; impossible to have `SI-19`.
- (-) Immediately breaks brownfield calls with `@autoclosure () -> String` (`Logger.warn`, `owsFail`, `owsFailDebug`, `appPrecondition`) and interpolated error reasons (`"bad tag \(t)"`) unless string interpolation and `@autoclosure` are separately modeled.

---

### Alternative 2: Keep Implicit Dropping, Flip `IgnoredExternArgValidator` to a Strict Compiler-Checked Allowlist *(Shipped for `SI-19`/`SI-34`)*

**Idea:** Keep the existing parameter-dropping mechanism (optionally fixing the worst quirk by no longer dropping modeled defaulted params when supplied, or extending rule #4 to error factories for `EN-07`), and replace the syntactic blocklist with a **compiler-checked allowlist**:

- **Omitted default expressions** on `//@ extern` declarations must be one of:
  - magic literals (`#file`, `#fileID`, `#filePath`, `#line`, `#column`, `#function`),
  - plain non-interpolated literals (`""`, `0`, `false`, `nil`),
  - empty `[]` / `[:]`, or compiler-bound payload-free enum cases.
- **Supplied ignored arguments** at call sites must be composed strictly from:
  - plain literals and magic literals,
  - compiler-bound non-IUO local variables, parameters, enum cases, or **stored** fields of modeled structs (resolved via `session.symbol(at:)` + `NominalCatalog`, rejecting computed properties like `b.label`),
  - string interpolation **only** where every interpolated segment is itself allowlisted **and** has a stdlib primitive type (`Int`, `UInt`, `Int32`, `Int64`, `UInt8`, `UInt16`, `UInt32`, `UInt64`, `Bool`, `String`, `Character`) whose formatting cannot trap or call user code,
  - tuples / arrays whose elements are recursively allowlisted.

**Trade-offs:**
- (+) Closes all 5 `SI-19` bypasses completely and soundly.
- (+) Preserves existing `Signal-iOS` / `tools/fixtures/` ergonomics with almost zero migration churn.
- (-) Leaves the underlying "why did `reason: String` or `max: Int = 100` get dropped?" magic heuristics intact.

---

### Alternative 3: Explicit Parameter Opt-In (`//@ extern(ignore: ...)`) + Compiler-Checked Allowlist

**Idea:** **Never silently drop a parameter.** By default, all parameters of `//@ extern` declarations behave like Alternative 1 (modeled and checked — except compiler magic `#file`/`#line`/`#function` defaults when omitted, which are provably constant).

When a brownfield declaration genuinely has diagnostic or unmodeled parameters that should be omitted from the Dafny signature, the author declares them explicitly on the `//@ extern` annotation:

```swift
//@ extern(ignore: message, file, function, line)
//@ requires false
func owsFail(
  _ message: @autoclosure () -> String,
  file: String = #fileID,
  function: String = #function,
  line: Int = #line
) -> Never { fatalError() }

extension CertificateError {
  //@ extern(ignore: reason)
  static func duplicateOID(reason: String) -> CertificateError { ... }
}
```

- Works uniformly across `func`, `static func`, and `init` (resolving `EN-07` cleanly with zero special cases).
- `//@ pure` still forbids `ignore:` (same determinism invariant).
- Ignored call-site arguments and omitted defaults are checked by the strict compiler-checked allowlist from Alternative 2.
- Generated Dafny records the ignored parameter names in the emitted header comment (e.g. `// Swift: owsFail (extern; ignored params: message, file, function, line)`).

**Trade-offs:**
- (+) Eliminates all four surprising implicit heuristics (`defaultValue != nil`, `hasAttr`, unmodeled-type erasure, contractless error-`init` `String`).
- (+) Every dropped parameter is visible in code review and in the generated `.dfy` audit trail.
- (+) Uniform across `func`, `static func`, and `init` — fixes `EN-07` naturally.
- (-) Small one-time annotation update on ~15 `//@ extern` declarations in `Signal-iOS` and `tools/fixtures/`.

---

### Alternative 4: Evaluate & Discard (Separate "Omit from Dafny Signature" from "Skip Checking Expression")

**Idea:** Notice that LemmaSwift currently conflates two independent decisions:
1. **Should parameter `p` appear in the Dafny `method {:axiom}` signature?** (Often *no* — e.g. a formatted log/error message string or a defaulted diagnostic flag is irrelevant to the proof.)
2. **Should the caller's argument expression for `p` be checked for traps and side effects?** (**YES** — because Swift evaluates it at runtime!)

With **Evaluate & Discard**, for any parameter omitted from the Dafny signature (ideally opted in via Alternative 3's `//@ extern(ignore: ...)` or Alternative 6's `//@ extern diagnostic`):
- **Modeled argument expressions** (e.g. `max: a / b` or `reason: makePrefix(n)`): lower the expression through the normal `ExpressionTranslator` and emit `.discard(expr)` in Dafny *before* the extern call! Dafny verifies all overflow, bounds, division, and precondition obligations on the argument, and simply doesn't pass the resulting value to the extern method.
- **String interpolations** (e.g. `"bad byte \(bytes[i]) at \(offset + 1)"`): lower each interpolated expression `bytes[i]` and `offset + 1` normally via `ExpressionTranslator`, emit `.discard(...)` for each, and verify each interpolated expression's type is a primitive (`Int`/`UInt*`/`Bool`/`String`/`Character`) whose interpolation cannot trap or invoke custom `CustomStringConvertible.description`.
- **Lazy `@autoclosure () -> String`**:
  - If the callee has `//@ requires false` (unreachable crash like `owsFail`), the call is dead code in Dafny anyway — even evaluating the inner expression inside the unreachable branch is vacuously satisfied!
  - If the callee is reachable (`Logger.warn`), conservatively evaluate the inner expression via `.discard(...)` (since logging may evaluate the autoclosure at runtime).
- **Omitted default arguments**:
  - Magic literals (`#file`, `#fileID`, `#filePath`, `#line`, `#column`, `#function`) are trivially safe and skipped.
  - Any other omitted default expression is either lowered via `.discard(...)` in the declaring scope or restricted to pure literals (fail-closed on `= fatalError()`).
- **Unmodeled-type arguments**: only allowed if the expression is a simple non-trapping reference (e.g. a local/parameter of an `//@ extern opaque` type) — computed properties like `b.label`, unmodeled calls, and IUO coercions are rejected fail-closed.

**Trade-offs:**
- (+) **Strictly stronger AND more ergonomic than a syntactic allowlist:** real brownfield code like `Logger.warn("len=\(arr[i])")` or `throw MyError(reason: "index \(i + 1)")` is **both accepted AND bounds/overflow-checked by Dafny**, while `b.label` (trapping computed property) and `"\(trappingCustomStruct)"` are soundly rejected!
- (+) Aligns directly with `EN-18` (explicit evaluation order and safety obligations) and with how `SI-24` already fixed `Swift.precondition` / `Swift.assert` (`line:` evaluated eagerly, `message` handled explicitly).
- (+) Eliminates the need for a separate ad-hoc `IgnoredExternArgValidator` syntax walker almost entirely — reuses the real `ExpressionTranslator` + `DafnyLowering`!
- (-) Slightly more implementation work than Alternative 2 (~100–150 LOC in `expressions-stdlib.swift` + `resolve.swift`), and requires care with evaluation order (arguments evaluated left-to-right alongside modeled arguments before the call).

---

### Alternative 5: Document Dropped `//@ extern` Arguments as Part of the §7 Trust Boundary

**Idea:** Keep `IgnoredExternArgValidator` as a lightweight sanity check (catching accidental `a[i]` / `1 / 0` mistakes), and explicitly document in `Docs/ISSUES.md` §7 and `SUBSET.md` that any call-site argument dropped by `//@ extern` (and any omitted default on an `//@ extern` declaration) is part of the `//@ extern` trust boundary surfaced by `dafny audit`.

**Trade-offs:**
- (+) Zero code churn; no risk of rejecting brownfield patterns.
- (-) Weakens the crisp boundary between "trusted extern implementation" and "verified caller body": a bug inside a `//@ verify` function (`throw MyError(reason: b.label)`) can crash even when `MyError.init` itself is completely bug-free.
- (-) Does not address the confusing implicit dropping heuristics (`defaultValue != nil`, contractless error-`init` `String`, `EN-07`).

---

### Alternative 6: Split `//@ extern` (Strict FFI) from `//@ extern diagnostic` (Logging / Error Sinks)

**Idea:** Recognize that Cluster 1 (foreign computations/constants) and Clusters 3–4 (logging/crash/error diagnostic sinks) are **different concepts**:
1. **`//@ extern`** (default): Strict FFI (Alternative 1). Every parameter is modeled (except omitted `#file`/`#fileID`/`#filePath`/`#line`/`#column`/`#function` magic defaults). No silent dropping of `defaultValue != nil`, no unmodeled-type erasure, no `String` magic.
2. **`//@ extern diagnostic`** (or `//@ extern(ignore: ...)` from Alternative 3): Explicitly marks a `Void` logger, `-> Never` crash helper, or `Error`-returning constructor/factory (`init` or `static func`) whose diagnostic parameters are omitted from the Dafny signature and checked via **Evaluate & Discard** (Alternative 4).

```swift
// Strict FFI: every param modeled, zero surprises
//@ extern
//@ ensures \result.count == 32 && \result.startIndex == 0
static func hash(_ data: Data) -> Data

// Explicit diagnostic sink: message/reason/source-location args evaluated for traps & discarded
//@ extern diagnostic
func owsFailDebug(
  _ message: @autoclosure () -> String,
  file: String = #fileID,
  function: String = #function,
  line: Int = #line
) {}

extension CertificateError {
  //@ extern diagnostic
  static func duplicateOID(reason: String) -> CertificateError { ... }
}
```

**Trade-offs:**
- (+) Makes normal `//@ extern` completely unsurprising and strict.
- (+) Cleanly solves `SI-19`, `EN-07`, and the `defaultValue != nil` quirk in one cohesive design.
- (+) Reads naturally to human auditors reviewing `dafny audit` output.
- (-) Introduces one new annotation keyword (`diagnostic` or `ignore:`) and requires migrating ~15 existing brownfield logger/error externs.

---

## 6. Recommendation & Open Questions

### What Shipped vs. Recommended Long-Term Direction

- **Shipped today (`SI-19`, `SI-34`):** **Alternative 2** (strict compiler-checked allowlist in `expressions-stdlib.swift:1318-1523` + `isSafeOmittedExternDefault` in `resolve.swift:1405-1451`) was chosen first to close all five `SI-19`/`SI-34` soundness gaps with zero migration churn across existing case studies. Regular defaulted modeled parameters also now lower their default expression into Dafny when omitted (`expressions-stdlib.swift:397-404`).
- **Not yet implemented (`EN-07`):** `tools/src/Compiler/annotations.swift:142-145` still permits only empty `//@ extern` or `opaque(...)` (Alternative 3 `//@ extern(ignore: ...)` and Alternative 4 Evaluate & Discard have not landed yet), so error-factory `static func`s still lack parity with rule #4 on error `init`s.

### Recommended Long-Term Direction: **Alternative 3 + Alternative 4** (Explicit Opt-In + Evaluate & Discard)

If we want `//@ extern` to become both **conceptually clean** and **sound without allowlist maintenance**, the originally recommended long-term combination remains:

1. **Stop silently dropping parameters by default:**
   - Omitted Swift magic source-location defaults (`#file`, `#fileID`, `#filePath`, `#line`, `#column`, `#function`) remain allowed automatically (they are compile-time constants that cannot trap).
   - Every other parameter on a `//@ extern` declaration is modeled by default.
   - Any parameter meant to be omitted from the Dafny signature must be declared explicitly (either per-parameter `//@ extern(ignore: reason, message)` or via `//@ extern diagnostic` on `Void`/`Never`/`Error` sinks — **Question 1 below**).
2. **Replace the static allowlist with Evaluate & Discard (Alternative 4):**
   - Lower modeled argument expressions and string-interpolation subexpressions through the normal `ExpressionTranslator` in Swift left-to-right argument order and emit `.discard(...)` so Dafny checks all traps (overflow, bounds, division, preconditions).
   - Allow string interpolation only when every interpolated subexpression has a primitive type (`Int`/`UInt*`/`Bool`/`String`/`Character`) with trap-free stdlib formatting (rejecting arbitrary `CustomStringConvertible` types unless modeled).
   - Keep rejecting trapping omitted defaults (`= fatalError()`) by allowing only trivial constant defaults (magic literals, plain literals, empty `[]`/`[:]`, payload-free enum cases) when a defaulted parameter is omitted.
   - Keep rejecting IUO coercions, unmodeled computed properties (`b.label`), and custom postfix operators fail-closed.

### Open Questions (Settled vs. Open for `EN-07`)

1. **Annotation surface *(Open)*:** Should we add explicit per-parameter `//@ extern(ignore: message, file, line)` (Alternative 3), role-based `//@ extern diagnostic` (Alternative 6), or extend rule #4 to error-returning `static func`s while keeping Alternative 2?
2. **Defaulted modeled parameters *(Settled — Shipped)*:** On `//@ extern func foo(x: Int = 0)`, omitting `x` now lowers the default `0` into Dafny as a normal modeled argument (`expressions-stdlib.swift:397-404`).
3. **Interpolation of non-primitive types *(Open)*:** In `swift-certificates` / `swift-asn1` (`"duplicate \(oid)"` where `oid` is an opaque `ASN1ObjectIdentifier`), is rejecting custom `CustomStringConvertible` interpolation acceptable, or should opaque types be allowed to opt into a `//@ extern opaque(..., printable)` / trusted-description capability?
4. **Reachable `@autoclosure` logging (`Logger.warn("...")`) *(Open)*:** Should LemmaSwift eventually check the autoclosure body via Evaluate & Discard (`.discard(...)`, Alternative 4), or stay with the static allowlist (Alternative 2)?
