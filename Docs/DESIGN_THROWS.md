# Design: Error Handling — Typed `throws(E)` and Untyped `throws`

> **Status:** Implemented (both Part I typed `throws(E)` / `Result<T, E>` and Part II untyped `throws` / `any Error`)  
> **Reference:** [SUBSET.md §Declarations and calls](SUBSET.md#declarations-and-calls)  
> **Implementation:** [`tools/src/Core/ir.swift`](../tools/src/Core/ir.swift), [`tools/src/Frontend/expressions-stdlib.swift`](../tools/src/Frontend/expressions-stdlib.swift), [`tools/src/Frontend/statements.swift`](../tools/src/Frontend/statements.swift), [`tools/src/Core/dafny.swift`](../tools/src/Core/dafny.swift), [`tools/src/Core/dafny-support.swift`](../tools/src/Core/dafny-support.swift)  
> **Tests:** [`tools/test-untyped-throws.sh`](../tools/test-untyped-throws.sh), [`tools/fixtures/throws-result.swift`](../tools/fixtures/throws-result.swift), [`tools/fixtures/untyped-throws.swift`](../tools/fixtures/untyped-throws.swift)

---

## Part I — Recap: Implemented Typed `throws(E)`

LemmaSwift models Swift 6 typed throwing functions (`throws(E)`) and `Swift.Result<T, E>` as pure, zero-axiom algebraic return values in Dafny (`0 dafny audit findings`):

```dafny
datatype SwiftResult<+T, +E> = Ok(value: T) | Err(error: E)
```

- **Lowering** ([ir.swift](../tools/src/Core/ir.swift), [dafny.swift](../tools/src/Core/dafny.swift)):
  - `func f(...) throws(E) -> T` (and throwing computed properties `var p: T { get throws(E) ... }`) → `method f(...) returns (res: SwiftResult<T, E>)` (`SwiftResult<(), E>` for `Void`).
  - `//@ pure` throwing functions lower via CPS (`lowerPureExpression` / `lowerPureExpressions`) to pure `function ... : SwiftResult<T, E> by method { ... }`.
  - `mutating func ... throws(E)` (`LS-B12`) returns `(self: Self, res: SwiftResult<T, E>)`, preserving `self` updates on both `Ok` and `Err` paths.
- **Control flow** ([expressions.swift](../tools/src/Frontend/expressions.swift), [expressions-stdlib.swift](../tools/src/Frontend/expressions-stdlib.swift), [statements.swift](../tools/src/Frontend/statements.swift)):
  - `throw e`, `try call(...)`, `try result.get()`, `try? expr` (with Swift's optional flattening; nested throwing subexpressions inside `try?` are rejected), and `do`/`do throws(E)`/`catch` (catch-all + enum-case patterns with automatic rethrow of uncovered cases).
- **Specifications** ([resolve-specs.swift](../tools/src/Compiler/resolve-specs.swift)): `SpecificationSource` types `\result` as `Swift.Result<T, E>` (or `Swift.Result<Swift.Void, E>`), natively checked by `swiftc` via `switch \result { case .success(let v): ... case .failure(let e): ... }`.
- **Validated in `Signal-iOS`**: `Data.removeFirstVarint() throws(VarintDecodingError)`, `BackupNonce.MetadataHeader.from(prefixBytes:) throws(ParsingError)`, and `CombinedFingerprints.checkAgainst(...) throws(MatchError)` (all verified with 0 errors).
- **Remaining limits (both parts):** rejects `rethrows`, `try!`, throwing `init`, throwing closures, `do` without `catch`, and calling throwing functions inside specifications.

---

## Part II — Untyped `throws` (`any Error`)

### 1. Motivation

Most existing Swift code — and high-value `Signal-iOS` crypto/quota targets — uses **untyped `throws`** (`func f() throws -> T`) throwing heterogeneous errors (`OWSAssertionError`, `OWSGenericError`, `CryptoKitError`), where proofs care about **success vs. failure** and the returned value on success rather than concrete existential error identity:

- **`Sha256HmacSiv`** (`SignalServiceKit/Cryptography/Sha256HmacSiv.swift:9-65`): `encrypt` / `decrypt` / `Data.^` — symbolic AEAD SIV round-trip (`decrypt(encrypt(data, key), key) == Ok(data)`) and length/IV-tamper rejection over uninterpreted `HMAC<SHA256>`.
- **`MessageBodyAttachmentLimits.validateMessageBodyProtos`** (`SignalServiceKit/Attachments/AttachmentLimits.swift:124-155`): exact partition conservation, per-category quotas (`<= 1` oversize, `<= 32` visual, `<= 1` non-visual), and mutual exclusion over opaque `SSKProtoAttachmentPointer`.
- Downstream targets: `SVR2PinHash`, `PngChunker`.

Under strict comments-only brownfield rules, we cannot rewrite `throws` to `throws(MyError)` in production files.

### 2. Alternatives Considered

| Approach | Comments-only? | Sound & auditable? | Verdict |
| --- | :---: | :---: | --- |
| **1. Rewrite Swift to typed `throws(E)`** | No | Yes | **Rejected** |
| **2. Infer closed sum of thrown types** | Yes | Fragile across `extern`/helper/dynamic errors | **Rejected** |
| **3. Abstract `SwiftAnyError` (`SwiftResult<T, SwiftAnyError>`) + fail-closed `throw`/`catch`** | Yes | **Yes** — sound erasure, no false equality, explicit `dafny audit` for `extern` error factories | **Implemented** |

### 3. Design

#### 3.1 Representation: `VerificationType.anyError` → `SwiftAnyError`

Emit on demand via `DafnySupportNeeds.anyError`:

```dafny
datatype SwiftAnyError = AnyError
```

- An untyped `func f(...) throws -> T` sets `errorType = .anyError` → `SwiftResult<T, SwiftAnyError>` (`SwiftResult<(), SwiftAnyError>` for `Void`).
- `supportsEquality(.anyError) == false` and `supportsHashability(.anyError) == false` (matching Swift: `any Error` is not `Equatable`/`Hashable`).
- Because neither Swift code nor `//@ ensures` can compare two `any Error` or `Result<T, any Error>` values with `==`, proofs can only distinguish `.success(v)` vs. `.failure(_)`, making `AnyError` a sound, zero-axiom abstraction (`0 dafny audit findings` for the carrier itself).
- `//@ pure` untyped `throws` and `mutating func ... throws` reuse the existing CPS and `(self, res)` lowering unchanged.

#### 3.2 Specifications (`//@ ensures`)

`SpecificationSource` types `\result` as `Swift.Result<T, any Swift.Error>` (or `Swift.Result<Swift.Void, any Swift.Error>`), natively typechecked by `swiftc`:

```swift
//@ verify
//@ ensures switch \result { case .success(let pair): data.count == 32 && key.count == 32 && pair.iv.count == 16 && pair.ciphertext.count == 32; case .failure: data.count != 32 || key.count != 32 }
static func encrypt(data: Data, key: Data) throws -> (iv: Data, ciphertext: Data)
```

#### 3.3 Evaluating `throw <expr>` (Soundness & `dafny audit`)

Discarding `throw expr` blindly would hide runtime traps (`throw makeErr(1 / x)`) or mutations. Instead:
1. **Modeled `Error` expressions** (e.g., modeled `enum MyError: Error` cases, rethrown `catch let e` bindings, or `//@ extern` functions returning `Error` / `any Error`): evaluate normally (checking all safety obligations), then return `Err(AnyError)`.
2. **Audited `//@ extern` error factories / initializers** (e.g., `OWSAssertionError(_:)`, `OWSGenericError(_:)` with string interpolation `"too many! \(validated)"`): checked by the compiler-backed allowlist (`validateIgnoredExternArgument` / `isSafeInterpolatedExpression` in `expressions-stdlib.swift`, `SI-19`/`SI-34`) to reject trapping/mutating diagnostic arguments, and surfaced in `dafny audit`.
3. **Un-externed / trapping `throw` expressions**: rejected fail-closed.

#### 3.4 `try`, `try?`, `do`/`catch`, and Typed ↔ Untyped Interop

| Construct | Inside Untyped `throws` | Inside Typed `throws(E)` | Inside Non-Throwing |
| --- | --- | --- | --- |
| `try untypedCall()` | Propagates `Err(AnyError)` | **Rejected** (unless caught) | **Rejected** |
| `try typedCall()` / `try r.get()` | **Widens** `Err(e: E)` → `Err(AnyError)` | Propagates `Err(e)` if `E` matches | **Rejected** |
| `try? untypedCall()` | `Ok(v) → Some(v)`, `Err(_) → None` (flattening) | Same | Same |
| `do { ... } catch` / `catch let e` | Catch-all allowed (`e: anyError`, rethrowable) | Catch-all allowed | Catch-all allowed |
| `catch .case` / `catch is E` / `catch let e as E` | **Rejected fail-closed** on untyped `do` | Allowed for modeled enum `E` | Allowed for modeled enum `E` |

### 4. Implementation & Test Coverage

- **Files**: [ir.swift](../tools/src/Core/ir.swift) (`.anyError`), [extract.swift](../tools/src/Frontend/extract.swift) (allow untyped `throws`), [types.swift](../tools/src/Frontend/types.swift) (`any Error` / `Error` → `.anyError`, `supportsEquality/Hashability = false`), [resolve-specs.swift](../tools/src/Compiler/resolve-specs.swift) & [resolve.swift](../tools/src/Frontend/resolve.swift) (`Result<T, any Swift.Error>` probe + `//@ extern` error `init` + throwing computed properties), [expressions-stdlib.swift](../tools/src/Frontend/expressions-stdlib.swift) (`resolvePropagatedErrorType` typed → untyped widening), [statements.swift](../tools/src/Frontend/statements.swift) (`throw` erasure + catch-all `do`/`catch`), [transform.swift](../tools/src/Core/transform.swift), [dafny-support.swift](../tools/src/Core/dafny-support.swift) & [dafny.swift](../tools/src/Core/dafny.swift) (on-demand `SwiftAnyError` + widened `tryPropagate`).
- **Test matrix** ([`tools/test-untyped-throws.sh`](../tools/test-untyped-throws.sh)):
  - *Positive*: basic / `//@ pure` / `Void` untyped `throws` (`0` audit findings), `mutating throws`, typed→untyped widening (`try typed()` & `try result.get()`), `try?` & catch-all `do`/`catch` + rethrow, `//@ extern` error constructor with interpolation (`1` audit finding).
  - *Negative (fail-closed)*: downcast/pattern `catch` on untyped `do`, calling untyped `throws` inside typed `throws(E)`, trapping/un-externed expression in `throw`, `==` on `Result<T, any Error>`.

---

## 5. Settled Decisions

1. **Zero-axiom carrier**: Uses on-demand `datatype SwiftAnyError = AnyError` (`0 dafny audit findings` for the carrier), with `supportsEquality(.anyError) == false`, `supportsHashability(.anyError) == false`, and downcast/pattern `catch` clauses rejected fail-closed.
2. **`//@ extern` error initializers**: Allowed on non-failable `init(...)` of `Error`-conforming types (mechanically verified by a `swiftc` `Swift.Error` conformance probe, surfaced by `dafny audit`, with the compiler-checked allowlist in `validateIgnoredExternArgument` / `isSafeInterpolatedExpression` checking ignored diagnostic/interpolated arguments).
3. **Contract ergonomics**: Uses root `switch \result { case .success(let v): ...; case .failure: ... }` in `//@ ensures`, natively typechecked by `swiftc` against `Swift.Result<T, any Swift.Error>`.
4. **Throwing initializers (`init(...) throws` / `throws(E)`)**: Deferred to a follow-up.
