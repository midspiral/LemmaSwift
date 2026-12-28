# [Proposal] Design: Verifying `Span<UInt8>`, `String.utf8`, and Bounded Scratch Buffers in LemmaSwift

> [!NOTE]
> ***Proposal* — Intentionally Not Yet Implemented:** This document is a forward-looking design proposal for a capability that is **not yet implemented** in `tools/` on purpose. It is staged here for design review before any implementation begins; see [SUBSET.md](../SUBSET.md) for what `lemmaswift` accepts today.

> **Status:** *Proposal* (intentionally not yet implemented — requires review before implementation)  
> **Motivating Case Studies:** `swift-http-types` (`HTTPFieldValue.swift` CRLF/OWS legalization, `HTTPField.tokenValidity`, `HTTPResponse.Status.isValidReasonPhrase` ISO Latin-1 bug, `HTTPResponse.Status.fieldValue`, `HTTPField.Name.init?(parsed:)`), `swift-asn1`, `swift-certificates`, `wireguard-apple`  
> **Related Docs:** [DESIGN_SWIFT_STRINGS.md](../DESIGN_SWIFT_STRINGS.md), [DESIGN_VALUE_SEMANTICS.md](../DESIGN_VALUE_SEMANTICS.md), [SUBSET.md](../SUBSET.md)

---

## 1. Problem & Motivation

Modern Swift 6.2+ systems libraries (starting with Apple's `swift-http-types`, `swift-asn1`, and `swift-nio`) write their security-critical parsing and sanitization kernels using four interlocking byte-level primitives:

1. **`borrowing Span<UInt8>`** (SE-0447): Non-escaping, bounds-checked read-only view of contiguous bytes — e.g. `HTTPField.tokenValidity(_ buffer: borrowing Span<UInt8>)` (`HTTPField.swift:301`) and `HTTPField.Value.isLegal(_ buffer: borrowing Span<UInt8>)` (`HTTPFieldValue.swift:251`).
2. **`some Collection<UInt8>` / `some Sequence<UInt8>`**: Generic byte-sequence overloads paired with `withContiguousStorageIfAvailable { Self.isLegal($0.span) }` fast paths (`HTTPFieldValue.swift:199-247`).
3. **Bounded scratch-buffer initializers**: `String(unsafeUninitializedCapacity: 3) { buffer in ... }` (`HTTPResponse.swift:104`) and `withUnsafeTemporaryAllocation(of: UInt8.self, capacity: n) { buffer in ... }` (`HTTPTypes+ISOLatin1.swift:26`, `HTTPFieldValue.swift`).
4. **`String.utf8` & `String.unicodeScalars`**: Dual-view validation and legalization over UTF-8 code units vs. Unicode scalars (`HTTPResponse.swift:119-154`, `HTTPFieldName.swift:75,100`).

### Concrete Security Payoffs in `swift-http-types`

1. **CRLF / NUL HTTP Header-Injection Immunity**: Prove that `HTTPField.Value.legalize(from:)` and `cleanUpAsLenient(from:)` NEVER emit `0x0D` (`\r`), `0x0A` (`\n`), or `0x00` (`NUL`), and `legalize` never emits leading/trailing OWS (`0x09`, `0x20`).
2. **RFC 9110 Token Validity & Fast/Slow Equivalence**: Prove `HTTPField.tokenValidity(_: borrowing Span<UInt8>)` and `tokenValidity(_: some Collection<UInt8>)` classify every byte sequence identically (`.canonical` / `.valid` / `.invalid`), ensuring `HTTPField.Name.init?(parsed:)` rejects every uppercase or non-`tchar` wire name (preventing regressions like PR #155).
3. **Catching Real Fast/Slow Encoding Bugs (Apple Bug #4)**: In `HTTPResponse.swift:123-154`, `isValidReasonPhrase` scans `reasonPhrase.utf8` accepting `0x80...0xFF`, whereas `legalizingReasonPhrase`'s slow path scans `reasonPhrase.unicodeScalars` rejecting any scalar `> 0xFF`. Because multi-byte UTF-8 encodings of non-Latin-1 characters (like `"😀"` = `[0xF0, 0x9F, 0x98, 0x80]`) have every UTF-8 byte in `0x80...0xFF`, `isValidReasonPhrase("😀")` returns `true` (bypassing sanitization), while `legalizingReasonPhrase("\n😀")` enters the slow path and replaces `"😀"` with `" "`! Modeling UTF-8 vs. Unicode scalars exposes this inconsistency automatically.
4. **Zero-Trap Scratch Initialization**: Prove `HTTPResponse.Status.fieldValue` (`String(unsafeUninitializedCapacity: 3)`) writes indices `0`, `1`, `2` strictly within bounds and produces 3 ASCII digits `'0'...'9'` whenever `0 <= code <= 999`.

---

## 2. Proposed Design

### 2.1 `borrowing Span<UInt8>` (and `Span<T>`) as Pure Sequences

Because Swift's `Span<T>` (SE-0447) is `~Escapable`, immutable, and strictly bounds-checked on every subscript:
- **VerificationType**: `.span(Element)` lowering directly to Dafny `seq<Element>` (for `Span<UInt8>`, `seq<SwiftUInt8>`).
- **Supported operations**:
  - `span.count` -> `|s|`
  - `span.isEmpty` -> `|s| == 0`
  - `span.indices` -> `MakeRange(0, |s|)` (already supported for `for i in span.indices`!)
  - `span[i]` -> `s[i]` with `assert 0 <= i < |s|`
  - `span[unchecked: i]` -> **same** `assert 0 <= i < |s|` (proving every unchecked access in production code is memory-safe!)
- **Ownership**: `borrowing` is already stripped cleanly by `AttributedTypeSyntax` in `types.swift:25`. Because `Span` is non-mutating and cannot alias mutable state within a pure function, pure value lowering to `seq<T>` is **100% sound**.

### 2.2 Read-Only `some Collection<UInt8>` / `some Sequence<UInt8>`

For functions parameterized by `some Collection<UInt8>` or `some Sequence<UInt8>` (where the body only iterates `for byte in bytes`, checks `bytes.isEmpty` / `bytes.count`, or calls `bytes.withContiguousStorageIfAvailable { ... }`):
- **Model**: Abstract the parameter as an arbitrary finite sequence `bytes: seq<SwiftUInt8>` (valid for all finite Swift collections/sequences with pure iteration).
- **`withContiguousStorageIfAvailable(body)`**:
  - Models nondeterministically as either returning `None` (non-contiguous collection) or `Some(body(bytes))` (contiguous storage holding the exact same `bytes` sequence!).
  - Consequently, verifying `isLegal(_ bytes: some Sequence<UInt8>)` **automatically proves** that the contiguous `Span` fast path and the iterator slow path satisfy the **same postcondition** on every input!
- **Soundness guard**: Reject any `some Sequence<UInt8>` body that calls unmodeled stateful methods or assumes multi-pass stability on a single-pass `Sequence` (only `Collection` guarantees identical re-iteration; for `Sequence`, allow at most one pass or `withContiguousStorageIfAvailable` followed by one fallback pass).

### 2.3 Bounded Scratch Buffers (`String(unsafeUninitializedCapacity:)` & `withUnsafeTemporaryAllocation`)

Rather than modeling raw pointers (`UnsafeMutablePointer`), model the **scoped initialization combinator** directly:

```swift
// Pattern 1: String(unsafeUninitializedCapacity: cap) { buffer in ... return initializedCount }
// Pattern 2: withUnsafeTemporaryAllocation(of: UInt8.self, capacity: cap) { buffer in ... }
```

**Dafny lowering using initialization-tracked slots:**
1. Assert `0 <= cap <= SwiftIntMax`.
2. Allocate a local array of optionals `var buf := seq(cap, _ => None);` (`seq<Option<SwiftUInt8>>`).
3. Every `buffer[i] = v`:
   - Asserts `0 <= i < |buf|` (proves zero buffer overflow!).
   - Updates `buf := buf[i := Some(v)]`.
4. Every read `buffer[i]`:
   - Asserts `0 <= i < |buf|` AND `buf[i].Some?` (proves zero uninitialized memory reads!).
5. On closure exit:
   - For `String(unsafeUninitializedCapacity: cap)`: given returned `n: Int`, asserts `0 <= n <= cap` AND `forall k :: 0 <= k < n ==> buf[k].Some?`, and constructs the resulting `String` from the UTF-8 byte sequence `seq(n, k => buf[k].value)` (asserting valid UTF-8 if required by the active text profile!).
   - For `withUnsafeTemporaryAllocation`: asserts `buffer` does not escape the closure (checked syntactically: `buffer` cannot be returned or captured).
6. For `HTTPResponse.Status.fieldValue` (`cap == 3`), Dafny immediately proves all 3 writes are in bounds, all 3 slots are initialized, `n == 3 <= 3`, and every byte is in `48...57` (`'0'...'9'`) — proving valid ASCII UTF-8!

### 2.4 Dual `String.utf8` and `String.unicodeScalars` Text Profiles

Extend `TextProfile` (`text.swift`) cleanly in two stages:

1. **Stage A (Immediate, under `asciiNoCR`)**:
   - Under `asciiNoCR`, every character is a single ASCII byte (`0...127`, excluding `\r`).
   - Expose `s.utf8` as `seq<SwiftUInt8>` (`AsciiStringToBytes(s)`) with `|s.utf8| == |s|` and `s.utf8[i] == s[i] as int`.
   - Unlocks `HTTPField.Name.isPseudo` (`self.rawName.utf8.first == UInt8(ascii: ":")`), `HTTPResponse.Status.isValidStatus` (`status.count == 3 && status.utf8.allSatisfy { (0x30...0x39).contains($0) }`), `HTTPResponse.Status.status` getter, and `HTTPField.Name.init?(parsed:)`!
   - **Important soundness note**: Under `asciiNoCR`, proofs apply only to ASCII strings — so `asciiNoCR` CANNOT detect UTF-8 multi-byte bugs like Bug #4 (`"😀"`). That requires Stage B!

2. **Stage B (`unicodeScalars` + RFC 3629 UTF-8 encoding)**:
   - Represent `SwiftText` as `seq<UnicodeScalar>` (`0 <= c <= 0x10FFFF`, excluding surrogates `0xD800...0xDFFF`).
   - Define `UTF8EncodeScalar(c: UnicodeScalar): seq<SwiftUInt8>` (1/2/3/4-byte RFC 3629 encoding) and `UTF8Bytes(s: seq<UnicodeScalar>): seq<SwiftUInt8>` as their concatenation.
   - Now `s.unicodeScalars` is `s`, while `s.utf8` is `UTF8Bytes(s)`!
   - Notice: for any scalar `c > 0xFF` (e.g. `c == 0x1F600`, `"😀"`), every byte of `UTF8EncodeScalar(c)` lies in `0x80...0xF4` (a subset of `0x80...0xFF`)! Thus Dafny immediately proves `isValidReasonPhrase("😀") == true` while `legalizingReasonPhrase`'s slow path maps `0x1F600` to `' '` (`0x20`), formally catching **Apple Bug #4**!

---

## 3. Phased Implementation Plan

1. **Phase 1 — `Span<UInt8>` & `asciiNoCR` `String.utf8`**:
   - Add `.span(VerificationType)` lowering to `seq<T>` in `types.swift`, `expressions.swift`, `statements.swift`.
   - Expose `String.utf8` (`first`, `count`, `isEmpty`, `allSatisfy`, `span`, `for byte in s.utf8`) under `asciiNoCR`.
   - **Immediate payoff**: Verifies `HTTPField.tokenValidity(_: borrowing Span<UInt8>)`, `HTTPField.Value.isLegal(_: borrowing Span<UInt8>)`, `HTTPField.Name.isPseudo` (eliminating `//@ extern`!), `HTTPField.Name.init?(parsed:)`, and `HTTPResponse.Status.isValidStatus`!
2. **Phase 2 — Bounded Scratch Buffers (`String(unsafeUninitializedCapacity:)` & `withUnsafeTemporaryAllocation`)**:
   - Initialization-tracked `seq<Option<SwiftUInt8>>` lowering in `statements.swift` / `expressions-stdlib.swift`.
   - **Immediate payoff**: Verifies `HTTPResponse.Status.fieldValue` and `HTTPField.Value.legalize(from: borrowing Span<UInt8>)` (proving CRLF/NUL injection immunity!).
3. **Phase 3 — `unicodeScalars` + RFC 3629 `UTF8Bytes` Profile**:
   - Implement `unicodeScalars` profile with exact UTF-8 byte projection.
   - **Immediate payoff**: Formally detects Apple Bug #4 (`HTTPResponse.Status.isValidReasonPhrase` vs. `legalizingReasonPhrase`) and verifies `HTTPTypes+ISOLatin1.swift`!

---

## 4. Testing Strategy

- **Positive tests**:
  - `borrowing Span<UInt8>` token validator and CRLF-rejection sanitizer.
  - `String(unsafeUninitializedCapacity: 3)` ASCII formatter proving all 3 bytes initialized and in `'0'...'9'`.
  - `withContiguousStorageIfAvailable` fast/slow path equivalence check.
- **Negative tests (must fail verification)**:
  - Writing `buffer[cap]` (off-by-one) in `withUnsafeTemporaryAllocation` -> fails bounds assertion!
  - Returning `initializedCount = 3` after only writing indices `0` and `1` in `String(unsafeUninitializedCapacity: 3)` -> fails `buf[2].Some?` initialization assertion!
  - Escaping `buffer` out of `withUnsafeTemporaryAllocation` -> rejected syntactically!
  - `isValidReasonPhrase` vs. `legalizingReasonPhrase` equivalence property under `unicodeScalars` -> refuted with non-Latin-1 counterexample (`c > 0xFF`)!
