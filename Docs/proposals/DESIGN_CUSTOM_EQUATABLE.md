# [Proposal] Design: Verified Custom `Equatable` (`static func ==`) and `Equatable`/`Hashable` Law Checking

> [!NOTE]
> ***Proposal* — Intentionally Not Yet Implemented:** This document is a forward-looking design proposal for a capability that is **not yet implemented** in `tools/` on purpose. It is staged here for design review before any implementation begins; see [SUBSET.md](../SUBSET.md) for what `lemmaswift` accepts today.

> **Status:** *Proposal* (intentionally not yet implemented — requires review before implementation)  
> **Motivating Case Studies:** `swift-http-types` (`HTTPFields.==` transitivity & `Hashable` bug, `HTTPField.Name.==`, `HTTPField.Value.==`, `HTTPResponse.Status.==`, `HTTPParsedFields.add(field:)`), `swift-certificates`, `wireguard-apple`, `swift-package-manager`  
> **Related Docs:** [DESIGN_SWIFT_HASHABLE.md](../DESIGN_SWIFT_HASHABLE.md), [DESIGN_VALUE_SEMANTICS.md](../DESIGN_VALUE_SEMANTICS.md), [SUBSET.md](../SUBSET.md)

---

## 1. Problem & Motivation

LemmaSwift currently accepts `==`, `!=`, and scalar/value `switch` matching on nominal value types (`struct` and `enum`) **only when `Equatable` is compiler-synthesized structurally** (or single-field `RawRepresentable`). Any nominal type that declares a custom `static func == (lhs: T, rhs: T) -> Bool` has `equalityReason != nil` in `nominals.swift`, which blocks:

1. **Verifying custom equality implementations themselves** and checking Swift's `Equatable` contract (reflexivity, symmetry, transitivity).
2. **Verifying callers of custom `==`**, including:
   - `switch field.name { case .method: ... case .contentLength: ... }` in `HTTPParsedFields.add(field:)` (Swift lowers expression pattern cases to `~=` which calls `HTTPField.Name.==`).
   - `if let contentLength = self.contentLength, contentLength != field.rawValue` in `HTTPParsedFields.add(field:)` (calls `HTTPField.Value.==`).
   - `HTTPFields.isEqualByNameIndex` and `HTTPFields.==` (`HTTPFields.swift:204-356`).
3. **Verifying container types that hold a field with custom `==`**, because `supportsEquality` checks every stored field recursively.

### Real-World Bug Motivation: `HTTPFields.==` in Apple's `swift-http-types`

In `Sources/HTTPTypes/HTTPFields.swift:204-277`, Apple implements a two-path custom `Equatable` for `HTTPFields` (multiset-by-name, order-preserving per name):

```swift
if pendingLeft.isEmpty {
    if lhs._fields[index].name == rhs._fields[index].name {
        if lhs._fields[index].value == rhs._fields[index].value {   // <-- BUG (line 235)
            continue
        } else {
            return false
        }
    } ...
}
...
if rhs._fields[pendingRight[match]] != lhs._fields[index] {         // <-- full HTTPField.== (line 252)
    return false
}
```

Line 235 compares `.value` (`String`, UTF-8 decoded, ignoring `indexingStrategy` and collapsing distinct invalid UTF-8 byte sequences to `U+FFFD`), whereas lines 252, 261, `isEqualByNameIndex` (line 351), and `HTTPFields.hash(into:)` (line 368) compare/hash the full `HTTPField` (`name` + `indexingStrategy` + `rawValue` bytes).

This breaks **both** `Equatable` transitivity and `Hashable` consistency:
- Let `f1 = HTTPField(name: .authorization, value: "secret")` (`.automatic`), `f2 = f1` with `indexingStrategy = .disallow`, `g = HTTPField(name: .accept, value: "*/*")`.
- Let `A = [f1, g]`, `B = [f2, g]`, `C = [g, f2]`.
- `A == B` is **`true`** (in-order fast path ignores `indexingStrategy`).
- `B == C` is **`true`** (disordered path matches identical `f2` and `g`).
- `A == C` is **`false`** (disordered path checks `f2 != f1` -> `true`!).
- `A.hashValue != B.hashValue` even though `A == B` (`Hashable` axiom violation!).
- `HTTPFields.isEqualByNameIndex(A, B)` is **`false`** even though `A == B`!

Automatic `Equatable` law checking in LemmaSwift would directly catch this class of production bug at compile/proof time.

---

## 2. Core Soundness Trap: Dafny Structural `==` vs. Swift Custom `==`

Dafny's built-in `==` on algebraic datatypes (`datatype T = MakeT(...)`) is always **structural equality** across all constructor fields. Using Dafny `==` for a Swift type with custom `==` is **unsound** in both directions:

| Swift type | Stored fields | Custom `==` | Structural `==` vs Custom `==` |
|---|---|---|---|
| `HTTPField.Name` | `rawName`, `canonicalName` | `lhs.canonicalName == rhs.canonicalName` | `Name("Accept","accept") == Name("ACCEPT","accept")` is `true` in Swift, **`false`** structurally |
| `HTTPResponse.Status` | `code`, `reasonPhrase` | `lhs.code == rhs.code` | `Status(200,"OK") == Status(200,"")` is `true` in Swift, **`false`** structurally |
| `HTTPField.Value` | `Storage` (`.string(String)` / `.bytes([UInt8])`) | bytewise comparison across variants | `.string("ok") == .bytes([111,107])` is `true` in Swift, **`false`** structurally |
| `HTTPFields` | `_fields: [HTTPField]` | order-independent across distinct names | `[a, b] == [b, a]` is `true` in Swift, **`false`** structurally |

Even more critically, Dafny's `set<T>` and `map<T, V>` key equality is hard-wired to Dafny structural `==`. If LemmaSwift allowed `Set<HTTPField.Name>` or `[HTTPField.Name: String]` to lower directly to `set<Name>` / `map<Name, SwiftText>`, then inserting `Name("Accept","accept")` and looking up `Name("ACCEPT","accept")` would return `None` in Dafny while returning `Some(...)` in Swift!

---

## 3. Proposed Design

### 3.1 Classification of Nominal Equality (`NominalEqualityKind`)

Replace the binary `equalityReason: String?` in `nominals.swift` with a three-way classification:

```swift
enum NominalEqualityModel {
  case structural                              // Synthesized Equatable (or single-field RawRepresentable / simple enum)
  case custom(witnessID: String)               // Verified pure `static func == (lhs: T, rhs: T) -> Bool`
  case unsupported(reason: String)             // Unverified custom `==` or unmodeled conformance
}
```

A nominal `T` enters `.custom(witnessID:)` **only when**:
1. `T` declares `static func == (lhs: T, rhs: T) -> Bool` (in its primary declaration or same-module extension).
2. That `static func ==` is annotated `//@ verify` and `//@ pure` (or explicitly `//@ extern` + `//@ pure`, which carries an explicit audit finding).
3. If `T` also declares a custom `static func !=`, either it is also verified pure (and proved equal to `!(lhs == rhs)`) or rejected.
4. No other unmodeled protocol conformance can silently override `==`.

### 3.2 Lowering Custom `==`, `!=`, and Expression-Pattern `switch`

1. **Direct comparisons (`a == b`, `a != b`)**:
   - When `lhs.type` has `.custom(witnessID)`, `expressions.swift` lowers `lhs == rhs` to `.call(witnessID, [lhs, rhs], .bool)` and `lhs != rhs` to `.unary("!", .call(witnessID, [lhs, rhs], .bool), .bool)` instead of `.binary("==", ...)`.
   - In specifications (`//@ requires`, `//@ ensures`, `//@ invariant`), `a == b` uses the **same** `T_eq(a, b)` so specifications match Swift's runtime `==` semantics.
   - Structural identity remains available in Dafny authored proofs via Dafny `==`, and if needed in Swift specs via `===` or explicit field comparisons (`a.rawName == b.rawName`).
2. **Expression-pattern `switch` (`switch field.name { case .method: ... }`)**:
   - Currently `statements-switch.swift` supports scalar/enum `switch` using structural `==`.
   - Extend `scalarSwitch` (or generalized value switch) so that when the scrutinee has `.custom(witnessID)` and every `case` item is a pure expression of type `T` (e.g. `.method`, `.scheme`, `.contentLength`), each branch condition lowers to `T_eq(scrutinee, patternExpr)` (matching Swift's standard `~=` default witness `{ pattern == value }`).
   - This immediately unlocks `HTTPParsedFields.add(field:)` (`Sources/HTTPTypes/HTTPParsedFields.swift:70-124`)!
3. **Lifted container equality (`Optional<T>`, `Array<T>`, structs containing `T`)**:
   - When a composite type `C` contains a type `T` with `.custom` equality (e.g. `HTTPField` has stored fields `name: HTTPField.Name` (`.custom`), `indexingStrategy` (`.structural`), `rawValue: HTTPField.Value` (`.custom`), and `HTTPField` itself has compiler-synthesized `Equatable`!):
     - Synthesized `Equatable` on `HTTPField` is **NOT** Dafny structural `==` — it is componentwise conjunction calling `Name_eq(lhs.name, rhs.name) && lhs.indexingStrategy == rhs.indexingStrategy && Value_eq(lhs.rawValue, rhs.rawValue)`!
     - Emit a helper Dafny function `SwiftEq_<Type>(a, b): bool` for any structural-synthesized composite (`struct`, `enum`, `Optional<T>`, `[T]`) whose transitive field/element types include a `.custom` equality type.
     - For `Array<T>.contains` and `Array<T>.firstIndex(of:)`, use `SwiftEq_T` in the existential/loop predicate instead of Dafny `==`.

### 3.3 Automatic `Equatable` Law Obligations

Every `//@ verify` `static func ==` on a type `T` conforming to `Swift.Equatable` automatically generates three Dafny proof obligations in `T.dfy`:

```dafny
lemma T_eq_reflexive(a: T)
  ensures T_eq(a, a)
{
}

lemma T_eq_symmetric(a: T, b: T)
  ensures T_eq(a, b) == T_eq(b, a)
{
}

lemma T_eq_transitive(a: T, b: T, c: T)
  requires T_eq(a, b) && T_eq(b, c)
  ensures T_eq(a, c)
{
}
```

- For simple canonical-field equalities (`HTTPField.Name.==`, `HTTPResponse.Status.==`), all three lemmas discharge automatically in <50 ms with empty bodies.
- For complex algorithms (`HTTPFields.==`), users can supply proofs in the additions-only `.dfy` file (or a `//@ invariant` on `T` if equivalence depends on a type invariant).
- If the implementation actually violates a law (like `HTTPFields.==` line 235), Z3 refuses `HTTPFields_eq_transitive` and produces a counterexample!
- For floating-point or intentionally non-equivalence custom `==` (if ever supported), an opt-out annotation `//@ non_equivalence_relation` would be explicit and audited (never silent).

### 3.4 Preserving `Set<T>` / `Dictionary<T, V>` Soundness (`Hashable`)

Types with `.custom` equality MUST continue to be **rejected** by `validateHashableKeyType` for `Set<T>` and `Dictionary<T, V>` keys unless an explicit canonical quotient key is verified:

- **Option A (Strict default — Phase 1 & 2)**: Keep `Set<T>` and `Dictionary<T, V>` restricted to structurally equal key types. Notice that `HTTPFields.isEqualByNameIndex` already keys its dictionary by `String` (`field.name.canonicalName`), NOT `HTTPField.Name`!
- **Option B (Canonical-key quotienting — Phase 3)**: Allow an optional pure canonical projection `key: T -> K` (where `K` has structural equality, e.g. `HTTPField.Name` -> `canonicalName: String`, `HTTPResponse.Status` -> `code: Int`) with two automatically verified obligations:
  1. `forall a, b :: T_eq(a, b) <==> key(a) == key(b)` (soundness & completeness of the quotient).
  2. `hash(into:)` depends only on `key(self)` (verifies the `Hashable` contract `a == b ==> hash(a) == hash(b)`).
  Then `Dictionary<T, V>` lowers to `map<K, V>` (or `map<K, (T, V)>` if keys are iterated) with exact Swift semantics!

---

## 4. Phased Implementation Plan

1. **Phase 1 — Verified `static func ==` & Expression-Pattern `switch`**:
   - Add `NominalEqualityModel.custom(witnessID:)` in `nominals.swift`.
   - Dispatch `==`, `!=`, and expression-pattern `switch` cases to `T_eq` in `expressions.swift` and `statements-switch.swift`.
   - Auto-emit `T_eq_reflexive`, `T_eq_symmetric`, `T_eq_transitive` proof obligations.
   - Keep `Set<T>` / `Dictionary<T, V>` keys rejected for `.custom` types.
   - **Immediate payoff**: Verifies `HTTPField.Name.==`, `HTTPResponse.Status.==`, and `HTTPParsedFields.add(field:)` (with `HTTPField.Value.==` either verified via Phase 1 + Span design or audited `//@ extern`).
2. **Phase 2 — Lifted Synthesized Equality on Containers & `Array<T>`**:
   - Emit `SwiftEq_<Composite>` when a synthesized-`Equatable` `struct`/`enum`/`Optional`/`Array` contains a `.custom`-equality member.
   - **Immediate payoff**: Verifies `HTTPField.==` (synthesized over custom `Name.==` and `Value.==`), `HTTPFields.isEqualByNameIndex`, and exposes the `HTTPFields.==` transitivity bug directly in Dafny!
3. **Phase 3 — Canonical-Key `Hashable` & `Set`/`Dictionary` Quotienting**:
   - Verify `hash(into:)` compatibility with `T_eq` and quotiented `Dictionary<T, V>` / `Set<T>` keys.
   - **Immediate payoff**: Verifies `HTTPURLResponse.init?(httpResponse:url:)` (`[HTTPField.Name: String]`) and proves `HTTPFields.hash(into:)` compatibility.

---

## 5. Testing Strategy

- **Positive tests**:
  - `HTTPField.Name`-style struct (`rawName`, `canonicalName`) with `static func ==` comparing `canonicalName`; verify `==`, `!=`, `switch` cases, and automatic reflexive/symmetric/transitive lemmas.
  - Synthesized `Equatable` wrapper struct containing a custom-`Equatable` field (Phase 2).
- **Negative tests (must fail verification)**:
  - Non-transitive `static func ==` (modeled directly on `HTTPFields.==` fast/slow mismatch) -> fails `T_eq_transitive`!
  - Non-symmetric `static func ==` -> fails `T_eq_symmetric`!
  - Using a custom-`Equatable` type as a `Dictionary` key or `Set` element without canonical-key proof -> rejected by `validateHashableKeyType`!
  - Unverified custom `static func ==` used in `==` or `switch` -> rejected with diagnostic pointing to missing `//@ verify` on `==`.
