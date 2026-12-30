# [Proposal] Design: Value-Type `inout` Parameters and Wrapping/Truncating Integer Arithmetic

> [!NOTE]
> ***Proposal* — Partially Implemented:** Core `inout` parameters, wrapping arithmetic (`&+`, `&-`, `&*`), `Range.map`, `flatMap`, `Array +=`, and bitvector mode remain **not yet implemented** in `tools/` and are staged here for design review. One item originally motivated here — **`T(truncatingIfNeeded:)`** (§3.2) — has since **shipped** under `EN-08`; see [SUBSET.md](../SUBSET.md) for what `lemmaswift` accepts today.

> **Status:** *Proposal* (`T(truncatingIfNeeded:)` shipped; `inout`, wrapping arithmetic, and collection/bitvector items remain unimplemented)  
> **Motivating Case Studies:** `duckduckgo-apple-browsers` (`SharedPackages/DuckWireGuard/Sources/DuckWireGuard/HChaCha20.swift` and `BLAKE2s.swift`, explicitly marked *"experimental and have not undergone a security audit"*), `KeePassium` (Argon2/Salsa20/ChaCha20), `swift-asn1`  
> **Related Docs:** [DESIGN_SWIFT_CHECKED.md](../DESIGN_SWIFT_CHECKED.md), [DESIGN_VALUE_SEMANTICS.md](../DESIGN_VALUE_SEMANTICS.md), [DESIGN_BROWNFIELD_IOS.md](../DESIGN_BROWNFIELD_IOS.md)

---

## 1. Problem & Motivation

Pure-Swift cryptographic primitives and low-level binary codecs rely heavily on three idioms, of which two remain rejected fail-closed by LemmaSwift today:

1. **Value-type `inout` helper functions** (e.g., `quarterRound(&state, 0, 4, 8, 12)` in `HChaCha20.swift:60`, `compress(&state, block: ..., count: ..., last: ...)` and `mix(&work, ...)` in `BLAKE2s.swift:79,97`) — **not yet implemented**.
2. **Wrapping modular arithmetic** (`&+`, `&-`, `&*`, `&+=`, `&-=`, `&*=`) for ARX ciphers (ChaCha20, BLAKE2s, SHA-256, SipHash), where modular wraparound modulo $2^{32}$ or $2^{64}$ is intentional rather than an overflow bug — **not yet implemented**.
3. **Truncating integer conversions** (`UInt8(truncatingIfNeeded: word >> ($0 * 8))` in `HChaCha20.swift:80`, `WireGuardCrypto.swift:113`, `BLAKE2s.swift:71`) — **shipped under `EN-08`** (`fixedTruncatingIfNeeded` in [`expressions-stdlib.swift:341-347`](../../tools/src/Frontend/expressions-stdlib.swift#L341-L347) and [`dafny.swift:713-719`](../../tools/src/Core/dafny.swift#L713-L719)) — alongside **fixed-width bit rotations** (`(word >> count) | (word << (32 - count))` in `HChaCha20.swift:72`, already expressible via checked bitwise shifts).

### Concrete Example: `HChaCha20.swift` (`duckduckgo-apple-browsers`)

```swift
private static func quarterRound(_ words: inout [UInt32], _ a: Int, _ b: Int, _ c: Int, _ d: Int) {
    words[a] = words[a] &+ words[b]
    words[d] = rotateRight(words[d] ^ words[a], by: chachaRightRotations.r1)
    words[c] = words[c] &+ words[d]
    words[b] = rotateRight(words[b] ^ words[c], by: chachaRightRotations.r2)
    words[a] = words[a] &+ words[b]
    words[d] = rotateRight(words[d] ^ words[a], by: chachaRightRotations.r3)
    words[c] = words[c] &+ words[d]
    words[b] = rotateRight(words[b] ^ words[c], by: chachaRightRotations.r4)
}

private static func rotateRight(_ word: UInt32, by count: UInt32) -> UInt32 {
    (word >> count) | (word << (32 - count))
}

private static func littleEndianBytes(_ word: UInt32) -> [UInt8] {
    (0..<4).map { UInt8(truncatingIfNeeded: word >> ($0 * 8)) }
}
```

**Verification payoff if supported:**
1. **Memory & shift safety across all 10 double-rounds (80 quarter-rounds) and BLAKE2s 10-round compression**: proves `state.count == 16`, every index `0 <= a, b, c, d < 16`, every shift count `0 < count < 32`, and exact 32-byte subkey / `[1, 32]`-byte digest output length with **zero audit findings**.
2. **Eliminating `//@ extern` on `WireGuardCrypto.hash`/`mac`/`hchacha20`**: turns unaudited pure-Swift crypto into verified Swift code (reducing `DDGDuckWireGuardProtocol` audit findings from 2 to 0).
3. **Functional RFC Known-Answer Test (KAT) proofs**: with optional `bv32` bitvector mode for ARX kernels, Dafny can prove RFC 7693 (`BLAKE2s`) and `draft-irtf-cfrg-xchacha-03` (`HChaCha20`) test vectors directly against the Swift source.

---

## 2. Part 1: Value-Type `inout` Parameters

### 2.1 Swift's Law of Exclusivity (SE-0176)
In Swift, `inout` parameters on value types follow **copy-in / copy-out value semantics** with **exclusive access**: two `inout` arguments in the same call may never overlap in memory (overlapping accesses like `swap(&a, &a)` or `f(&arr[i], &arr[j])` trap at runtime under Swift's exclusivity enforcement).

Therefore, when LemmaSwift enforces **non-overlapping `inout` paths**, `inout` parameters require **zero heap modeling** — they generalize LemmaSwift's existing `mutating` `self` lowering (`self_in -> self_out`) to arbitrary named `inout` parameters!

### 2.2 Supported Subset (Phase 1)
1. **Callee declarations**:
   - Any verified free function, static method, or instance method may declare one or more `inout` parameters of any modeled value type (`[UInt32]`, `Data`, `Int`, `struct`, `enum`, etc.).
   - Inside the callee, `inout` parameters are mutable local variables initialized from `<param>_in`, and `\old(param)` is permitted in `//@ ensures`, loop `//@ invariant`s, and body `//@ assert`s (matching `mutating` `self`).
   - `inout` functions may be `throws` (copy-out still happens on both `Ok` and `Err` exits, matching Swift!).
   - `inout` functions cannot be `//@ pure` (they mutate caller state).
2. **Call sites (Statement & Direct-Binding Positions Only)**:
   - Just like `mutating` method calls, calls with `&arg` arguments must appear as standalone statements, `let x = f(&a, ...)`, `return f(&a, ...)`, or `try` variants — never buried inside nested subexpressions (eliminating evaluation-order ambiguity).
   - Each `&arg` must resolve to a mutable path (`mutablePath` in `statements.swift`: local variable `x`, struct field `s.f`, or array element `a[i]`).
3. **Static Non-Aliasing / Disjointness Check**:
   - **Rule 1 (Single `inout` parameter, e.g., `quarterRound(&state, ...)`):** Always disjoint from `self` unless `arg`'s root is `self` in a `mutating` method (in which case passing `&self` or `&self.field` to another `mutating` method on `self` is rejected fail-closed).
   - **Rule 2 (Multiple `inout` parameters `f(&p1, &p2)`):** Allowed iff `p1` and `p2` have **distinct root variables** (`rootID1 != rootID2`), OR the same root struct with **distinct top-level stored field names** (`s.a` vs `s.b`). Passing two elements of the same array (`f(&arr[i], &arr[j])`) is **rejected fail-closed** in Phase 1 (or gated in Phase 2 by emitting `assert i != j;` before the call!).
   - **Rule 3 (No value-read alias of an `inout` root in the same call):** If `&x` is passed as an `inout` argument, `x` (or a projection of `x`) may still appear in earlier/later value arguments? In Swift, value arguments are evaluated left-to-right before exclusive access begins for subsequent `&x` arguments, EXCEPT reading `x` *after* `&x` traps under SE-0176! Phase 1 rejects any call where an `inout` root `x` is also read in another argument of the same call (fail-closed, zero subtle exclusivity bugs).

### 2.3 IR & Dafny Lowering
Extend `VerificationParameter` with `isInOut: Bool` (or track `inoutParameters: [VerificationParameter]` on `VerificationFunction`) and generalize `.mutatingCall` in `ir.swift` to `.effectfulCall(targets: [(rootID, path)], calleeID, arguments, bindResult)`:
- **Dafny signature**:
  ```dafny
  method HChaCha20_quarterRound(words_in: SwiftArray<SwiftUInt32>, a: SwiftInt, b: SwiftInt, c: SwiftInt, d: SwiftInt)
    returns (words: SwiftArray<SwiftUInt32>)
    requires ...
    ensures ...
  {
    words := words_in;
    ...
  }
  ```
- **Call-site lowering**:
  ```dafny
  state := HChaCha20_quarterRound(state, 0, 4, 8, 12);
  ```
  For a nested path like `&s.words`:
  ```dafny
  var tmp_out := HChaCha20_quarterRound(s.words, 0, 4, 8, 12);
  s := s.(words := tmp_out);
  ```
- **Throwing `inout` call**:
  Returns `(words: SwiftArray<SwiftUInt32>, res: SwiftResult<T, E>)`; caller always writes back `words` BEFORE checking `if res.Err? { ... }` — faithfully matching Swift's copy-out-on-throw semantics!

---

## 3. Part 2: Wrapping Arithmetic & `T(truncatingIfNeeded:)`

### 3.1 Wrapping Operators (`&+`, `&-`, `&*`, `&+=`, `&-=`, `&*=`)
In Swift, wrapping operators are total on every fixed-width integer type (`UInt8`, `UInt16`, `UInt32`, `UInt64`, `UInt`, `Int32`, `Int64`, `Int`) and **never trap**.

#### Exact Zero-Axiom Dafny Semantics
For **unsigned** width $W$ with modulus $M = 2^W$:
- `a &+ b` $\mapsto$ `((a as int) + (b as int)) % M`
- `a &- b` $\mapsto$ `((a as int) - (b as int)) % M` (note: in Dafny, Euclidean `%` always returns a value in `[0, M - 1]`, matching two's-complement wraparound even when `a < b`! E.g. `(0 - 1) % 256 == 255` in Dafny!)
- `a &* b` $\mapsto$ `((a as int) * (b as int)) % M`

For **signed** width $W$ with half-range $H = 2^{W-1}$ and modulus $M = 2^W$ (under `swiftChecked`; rejected under `mathematical` since mathematical `Int` has no bit-width):
- Helper `WrapSignedW(x: int): SwiftIntW`:
  ```dafny
  function WrapSigned64(x: int): SwiftInt
  {
    var r := x % 18446744073709551616;
    if r >= 9223372036854775808 then r - 18446744073709551616 else r
  }
  ```
- `a &+ b` $\mapsto$ `WrapSignedW((a as int) + (b as int))`
- `a &- b` $\mapsto$ `WrapSignedW((a as int) - (b as int))`
- `a &* b` $\mapsto$ `WrapSignedW((a as int) * (b as int))`
- **Zero axioms**: Every `WrapSignedW` is a 2-line transparent Dafny function verified automatically!
- **Under `integerModel = "mathematical"`**: Wrapping operators on `Int` are rejected fail-closed (`Wrapping arithmetic on Int requires integerModel = "swiftChecked"`), while wrapping operators on explicit fixed-width types (`UInt32`, `UInt64`, `Int32`, `Int64`, `UInt8`, `UInt16`) remain well-defined and allowed!

### 3.2 `T(truncatingIfNeeded: x)` *(Implemented under `EN-08`)*
This piece is **already implemented** in `tools/` (`BuiltinOp.fixedTruncatingIfNeeded` in [`ir.swift:200`](../../tools/src/Core/ir.swift#L200), [`expressions-stdlib.swift:341-347`](../../tools/src/Frontend/expressions-stdlib.swift#L341-L347), and [`dafny.swift:713-719`](../../tools/src/Core/dafny.swift#L713-L719)) with the exact zero-axiom modulo semantics below:
- Target unsigned $M = 2^W$: `((x as int) % M)` (in Dafny, Euclidean `%` maps negative signed `x` to the exact two's-complement unsigned residue in `[0, M - 1]`, e.g., `(-1) % 256 == 255`).
- Target signed $W$: `(var trVal := ((x as int) % M); if trVal <= max then trVal else trVal - M)` wrapped in `AsIntW` when checked.
- Zero axioms, supported across all modeled fixed-width integer types and `Int`.

### 3.3 Additional Small Collection/Range Operations Used by `HChaCha20` & `BLAKE2s`
- `Range<Int>.map { ... }` (e.g., `(0..<8).map { littleEndianWord(keyBytes, at: $0 * 4) }`, `(0..<4).map { UInt8(truncatingIfNeeded: word >> ($0 * 8)) }`) — lowers to a sequence comprehension `seq(hi - lo, i => ...)`, zero axioms.
- `[T].flatMap(transform)` (e.g., `Array.flatMap(littleEndianBytes)` in `HChaCha20.swift:57`) — lowers to a zero-axiom `SeqFlatMap` helper.
- `Array += Array` (`state += ...` in `HChaCha20.swift:45-46`) — lowers to `state := state + rhs` with checked length bound.

---

## 4. Solver Strategy for Bitwise Shifts & Rotations

LemmaSwift's pure-arithmetic `BitAnd32`/`BitOr32`/`BitXor32`/`BitShl32`/`BitShr32` ([DESIGN_BROWNFIELD_IOS.md §3](../DESIGN_BROWNFIELD_IOS.md)) is ideal for **safety & framing proofs** of `HChaCha20` and `BLAKE2s` (`state.count == 16`, shift counts in `0..<32`, output length == 32, zero traps) — all of which verify in seconds without unfolding bit-level XORs.

For **bit-exact functional equivalence** (e.g., proving `HChaCha20.deriveSubkey` matches an RFC test vector or proving `rotateRight(rotateRight(x, 16), 16) == x`):
- Pure recursive `BitXorBounded` over `2^32` requires 32 recursive unfoldings and will time out Z3.
- **Optional Phase 2 enhancement**: Add a per-module TOML option `bitwiseModel = "arithmetic" | "bitvector"` (default `"arithmetic"`). Under `"bitvector"`, `BitAnd32`/`BitOr32`/`BitXor32`/`BitShl32`/`BitShr32` delegate to Dafny `bv32` (`((a as bv32) ^ (b as bv32)) as int`), which Z3's QF_BV theory decides instantly on fixed-width ARX rounds while still requiring zero axioms.

---

## 5. Out of Scope (Explicit Non-Goals)
- **Unsafe pointers**: `withUnsafeBytes`, `UnsafeMutableBufferPointer`, `MemoryLayout` (remain out of scope; use `//@ extern` at the boundary).
- **Overlapping `inout` array elements (`f(&a[i], &a[j])`)**: rejected fail-closed in Phase 1 (Phase 2 may emit `assert i != j;`).
- **Side-channel / constant-time guarantees**: Verification proves functional correctness, bounds safety, and arithmetic safety — not microarchitectural timing invariance.

---

## 6. Verification Plan & Test Matrix

### Positive Tests (`tools/fixtures/inout-wrapping.swift`)
1. Single `inout` array mutation (`quarterRound(&state, a, b, c, d)` with `requires state.count == 16`, `ensures state.count == 16`, verifying `HChaCha20`-style 10 double-rounds).
2. Multiple disjoint `inout` arguments (`swapTwo(&a, &b)` with distinct local roots, plus disjoint struct fields `bump(&pair.first, &pair.second)`).
3. Throwing `inout` method verifying copy-out mutation is preserved on `Err` return path.
4. Wrapping `&+`, `&-`, `&*` on `UInt8`/`UInt32`/`UInt64`/`Int` (including `UInt8.max &+ 1 == 0`, `UInt8(0) &- 1 == 255`, `Int.max &+ 1 == Int.min`).
5. *(Already covered by existing `EN-08` tests)* `UInt8(truncatingIfNeeded:)` on `UInt32` and negative `Int` (`UInt8(truncatingIfNeeded: -1) == 255`).

### Negative Tests (`tools/test-inout-wrapping.sh`)
1. Overlapping `inout` roots `swapTwo(&x, &x)` rejected fail-closed.
2. Same-array `inout` elements `swapTwo(&arr[i], &arr[j])` rejected fail-closed in Phase 1.
3. Reading `x` in a value argument alongside `&x` in the same call rejected fail-closed.
4. `inout` parameter on a `//@ pure` function rejected fail-closed.
5. Wrapping `&+` on `Int` rejected fail-closed under `integerModel = "mathematical"`.
6. Wrong wrapping postcondition (`UInt8.max &+ 1 == 256` or `UInt32.max &+ 1 == 1`) rejected by Dafny.
