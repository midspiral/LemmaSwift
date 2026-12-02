# Design: Error Handling — Typed `throws(E)` Recap & Untyped `throws` Proposal

> **Status**:
> - **Part I — Typed `throws(E)` & `Result<T, E>`**: **Implemented** (verified across 3 `Signal-iOS` modules).
> - **Part II — Untyped `throws` (`any Error`)**: **Proposed** (for design review before implementation).

---

## Part I — Recap: Implemented Typed `throws(E)`

LemmaSwift models Swift 6 typed throwing functions (`throws(E)`) and `Swift.Result<T, E>` as pure, zero-axiom algebraic return values in Dafny (`0 dafny audit findings`):

```dafny
datatype SwiftResult<+T, +E> = Ok(value: T) | Err(error: E)
```

- **Lowering** ([ir.swift](../tools/src/ir.swift), [dafny.swift](../tools/src/dafny.swift)):
  - `func f(...) throws(E) -> T` → `method f(...) returns (res: SwiftResult<T, E>)` (`SwiftResult<(), E>` for `Void`).
  - `//@ pure` throwing functions lower via CPS (`cpsLowerExpression`) to pure `function ... : SwiftResult<T, E> by method { ... }`.
  - `mutating func ... throws(E)` (`LS-B12`) returns `(self: Self, res: SwiftResult<T, E>)`, preserving `self` updates on both `Ok` and `Err` paths.
- **Control flow** ([expressions.swift](../tools/src/expressions.swift), [statements.swift](../tools/src/statements.swift)):
  - `throw e`, `try call(...)`, `try result.get()`, `try? expr` (with Swift's optional flattening), and `do`/`catch` (catch-all + enum-case patterns with automatic rethrow of uncovered cases).
- **Specifications** ([resolve.swift](../tools/src/resolve.swift)): `SpecificationSource` types `\result` as `Swift.Result<T, E>` (or `Swift.Result<Swift.Void, E>`), natively checked by `swiftc` via `switch \result { case .success(let v): ... case .failure(let e): ... }`.
- **Validated in `Signal-iOS`**: `Data.removeFirstVarint() throws(VarintDecodingError)`, `BackupNonce.MetadataHeader.from(prefixBytes:) throws(ParsingError)`, and `CombinedFingerprints.checkAgainst(...) throws(MatchError)` (all verified with 0 errors).
- **Current limits**: rejects untyped `throws`, `rethrows`, `try!`, throwing `init`, throwing closures, `do` without `catch`, and calling throwing functions inside specifications.

---

## Part II — Proposal: Untyped `throws` (`any Error`)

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
| **3. Abstract `SwiftAnyError` (`SwiftResult<T, SwiftAnyError>`) + fail-closed `throw`/`catch`** | Yes | **Yes** — sound erasure, no false equality, explicit `dafny audit` for `extern` error factories | **Proposed** |

### 3. Proposed Design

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
//@ ensures data.count != 32 || key.count != 32 ==> (switch \result { case .success: false case .failure: true })
//@ ensures data.count == 32 && key.count == 32 ==> (switch \result { case .success(let pair): pair.iv.count == 16 && pair.ciphertext.count == 32 case .failure: false })
static func encrypt(data: Data, key: Data) throws -> (iv: Data, ciphertext: Data)
```

#### 3.3 Evaluating `throw <expr>` (Soundness & `dafny audit`)

Discarding `throw expr` blindly would hide runtime traps (`throw makeErr(1 / x)`) or mutations. Instead:
1. **Modeled `Error` expressions** (e.g., modeled `enum MyError: Error` cases, rethrown `catch let e` bindings, or `//@ extern` functions returning `Error` / `any Error`): evaluate normally (checking all safety obligations), then return `Err(AnyError)`.
2. **Audited `//@ extern` error factories / initializers** (e.g., `OWSAssertionError(_:)`, `OWSGenericError(_:)` with string interpolation `"too many! \(validated)"`): reuse `LS-B14b`'s `IgnoredExternArgValidator` to reject trapping/mutating diagnostic arguments, and surface every `//@ extern` error constructor in `dafny audit`.
3. **Un-externed / trapping `throw` expressions**: rejected fail-closed.

#### 3.4 `try`, `try?`, `do`/`catch`, and Typed ↔ Untyped Interop

| Construct | Inside Untyped `throws` | Inside Typed `throws(E)` | Inside Non-Throwing |
| --- | --- | --- | --- |
| `try untypedCall()` | Propagates `Err(AnyError)` | **Rejected** (unless caught) | **Rejected** |
| `try typedCall()` / `try r.get()` | **Widens** `Err(e: E)` → `Err(AnyError)` | Propagates `Err(e)` if `E` matches | **Rejected** |
| `try? untypedCall()` | `Ok(v) → Some(v)`, `Err(_) → None` (flattening) | Same | Same |
| `do { ... } catch` / `catch let e` | Catch-all allowed (`e: anyError`, rethrowable) | Catch-all allowed | Catch-all allowed |
| `catch .case` / `catch is E` / `catch let e as E` | **Rejected fail-closed** on untyped `do` | Allowed for modeled enum `E` | Allowed for modeled enum `E` |

### 4. Implementation & Test Plan

- **Files**: [ir.swift](../tools/src/ir.swift) (`.anyError`), [extract.swift](../tools/src/extract.swift) (allow untyped `throws`), [types.swift](../tools/src/types.swift) (`any Error` / `Error` → `.anyError`, `supportsEquality/Hashability = false`), [resolve.swift](../tools/src/resolve.swift) (`Result<T, any Swift.Error>` probe + `//@ extern` error `init`), [expressions.swift](../tools/src/expressions.swift) (typed → untyped widening), [statements.swift](../tools/src/statements.swift) (`throw` erasure + catch-all `do`/`catch`), [transform.swift](../tools/src/transform.swift) & [dafny.swift](../tools/src/dafny.swift) (on-demand `SwiftAnyError` + widened `tryPropagate`).
- **Test matrix** (`tools/test-untyped-throws.sh`):
  - *Positive*: basic / `//@ pure` / `Void` untyped `throws` (`0` audit findings), `mutating throws`, typed→untyped widening (`try typed()` & `try result.get()`), `try?` & catch-all `do`/`catch` + rethrow, `//@ extern` error constructor with interpolation (`1` audit finding).
  - *Negative (fail-closed)*: downcast/pattern `catch` on untyped `do`, calling untyped `throws` inside typed `throws(E)`, trapping/un-externed expression in `throw`, `==` on `Result<T, any Error>`.

---

## 5. Open Questions for Review

1. **`datatype SwiftAnyError = AnyError` (0 axioms) vs. `type {:axiom} SwiftAnyError(!new)`**: With `supportsEquality(.anyError) == false` and downcast catches rejected, `datatype SwiftAnyError = AnyError` is sound, deterministic (`//@ pure`-friendly), and zero-axiom (while `//@ extern` error factories are still audited). Prefer zero-axiom `datatype` or audited `type {:axiom}`?
2. **`//@ extern` on error initializers**: Production Swift frequently writes `throw OWSGenericError("msg \(x)")`. Should we allow `//@ extern` on `init(...)` of unmodeled `Error`-conforming types in `Externs.swift` (validated by `IgnoredExternArgValidator` and surfaced by `dafny audit`)?
3. **Contract ergonomics**: Stick strictly to `switch \result { case .success(let v): ... case .failure: ... }` in `//@ ensures` for v1 (matching typed `throws(E)`), or add convenience helpers?
4. **Throwing initializers (`init(...) throws` / `throws(E)`)**: Defer to a follow-up, or include in this pass?
