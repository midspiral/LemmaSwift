# [Proposal] Design: Nominal `//@ invariant` and `Codable`/`Decodable` Boundary Enforcement

> [!NOTE]
> ***Proposal* — Intentionally Not Yet Implemented:** Forward-looking design staged for review; see [SUBSET.md](../SUBSET.md) for what `lemmaswift` accepts today.

> **Tracks:** [`ISSUES_FROM_STUDY.md` `KS-09`](../ISSUES_FROM_STUDY.md#ks-09-struct-level--invariant-and-verified-codable-deserialization-boundaries), [`ISSUES.md` `EN-13`](../ISSUES.md#en-13-throwing-initializers-custom-subscripts-property-observers-and-higher-order-closures)  
> **Related Docs:** [DESIGN_INITIALIZERS.md](../DESIGN_INITIALIZERS.md), [DESIGN_STRUCTURAL_EQUALITY_GATE.md](../DESIGN_STRUCTURAL_EQUALITY_GATE.md), [DESIGN_SWIFT_CHECKED.md](../DESIGN_SWIFT_CHECKED.md)  
> **Primary Files:** [`tools/src/Compiler/annotations.swift`](../../tools/src/Compiler/annotations.swift), [`tools/src/Frontend/nominals.swift`](../../tools/src/Frontend/nominals.swift), [`tools/src/Compiler/sourcekit.swift`](../../tools/src/Compiler/sourcekit.swift), [`tools/src/Core/dafny.swift`](../../tools/src/Core/dafny.swift)

---

## 1. Concrete Examples & Verification Conditions

LemmaSwift stays **100% comments-only** and injects **zero runtime checks**. Enforcement splits cleanly into two halves:
1. **Dafny VCs** prove your Swift constructors/factories establish `//@ invariant` for *every* possible input (or fail closed by throwing / returning `nil`).
2. **`swiftc` + whole-module SILGen** prove no unverified Swift code (including `Codable`/`Decodable`) can construct or mutate the type without going through those verified functions.

### Example 1: Invariant-Bearing Value Type (`Rational`)

```swift
//@ invariant denominator > 0
//@ invariant numerator >= -9_223_372_036_854_775_807
//@ invariant Rational.gcd(Rational.absSafe(numerator), denominator) == 1
public struct Rational: Equatable, Hashable, Codable, Sendable {
    public let numerator: Int
    public let denominator: Int

    private enum CodingKeys: String, CodingKey { case numerator, denominator }

    // Private unchecked init: callable ONLY from `//@ verify` members of Rational.
    private init(uncheckedNumerator: Int, uncheckedDenominator: Int) {
        self.numerator = uncheckedNumerator
        self.denominator = uncheckedDenominator
    }

    // Total `//@ verify` factory: NO `//@ requires` — must handle EVERY (Int, Int).
    //@ verify
    public static func make(_ numerator: Int, _ denominator: Int) throws(KitchenScaleError) -> Rational {
        if denominator == 0 { throw .zeroDenominator }
        if numerator < -9_223_372_036_854_775_807 || denominator < -9_223_372_036_854_775_807 {
            throw .arithmeticOverflow
        }
        let signedNum = denominator < 0 ? -numerator : numerator
        let posDen = denominator < 0 ? -denominator : denominator
        if signedNum == 0 { return Rational(uncheckedNumerator: 0, uncheckedDenominator: 1) }
        let g = gcd(absSafe(signedNum), posDen)
        let redAbs = absSafe(signedNum) / g
        return Rational(uncheckedNumerator: signedNum < 0 ? -redAbs : redAbs, uncheckedDenominator: posDen / g)
    }

    //@ verify
    public func negated() -> Rational {
        return Rational(uncheckedNumerator: -numerator, uncheckedDenominator: denominator)
    }

    // Unverified Decodable glue: extracts raw Ints, delegates solely to total `Rational.make`.
    // Swift still synthesizes `encode(to:)` automatically for `Codable`.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let n = try c.decode(Int.self, forKey: .numerator)
        let d = try c.decode(Int.self, forKey: .denominator)
        do {
            self = try Rational.make(n, d)  // or `try self.init(numerator: n, denominator: d)` once EN-13 lands
        } catch {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "Invalid \(n)/\(d)")
            )
        }
    }
}
```

#### Generated Dafny VCs (no Dafny method is emitted for `init(from:)`)

```dafny
predicate Valid_Rational(v: Rational) {
  v.denominator > 0
  && v.numerator >= -9223372036854775807
  && Rational_gcd(Rational_absSafe(v.numerator), v.denominator) == 1
}

// Producer VC: NO extra `requires` — proved for ALL 64-bit Int pairs ((1,0), (2,4), (Int.min,1), ...).
method Rational_make(numerator: SwiftInt, denominator: SwiftInt)
  returns (res: SwiftResult<Rational, KitchenScaleError>)
  ensures res.Ok? ==> Valid_Rational(res.value)          // <-- VC proved by Z3

// Consumer VC: `Valid_Rational(self)` assumed on entry (zero runtime checks), proved on exit.
method Rational_negated(self: Rational) returns (res: Rational)
  requires Valid_Rational(self)
  ensures Valid_Rational(res)                            // <-- VC proved by Z3
```

#### What catches each bug

| Failure mode | Caught by |
| --- | --- |
| Delete custom `init(from:)` (rely on synthesized `Decodable`) | **SILGen check** — synthesized `init(from:)` directly constructs `struct $Rational` |
| Write `init(from:)` doing `self.numerator = n; self.denominator = d` or calling `private init(unchecked...)` | **SILGen check** — unverified function directly constructs `Rational` or calls unchecked `init` |
| Delegate `init(from:)` to a verified `make` that has `//@ requires d != 0` | **Frontend check** — unverified-reachable producer is not total |
| Forget `denominator == 0`, `Int.min`, or `gcd` reduction inside `Rational.make` | **Dafny VC** — `ensures res.Ok? ==> Valid_Rational(res.value)` fails in Z3 |
| Decode corrupted JSON `{"numerator":1,"denominator":0}` at runtime | **Runtime `DecodingError`** — `Rational.make(1, 0)` is proven to throw |

---

### Example 2: Full `Codable` (`Encodable` + `Decodable`) Across Nested & Composite Types

In real apps, three `Codable` patterns appear together:
1. **`Encodable` (`encode(to:)`):** Read-only; both Swift-synthesized and custom `encode(to:)` are always allowed with zero extra VCs.
2. **Outer struct with NO extra `//@ invariant` (`Ingredient`):** Keeps **standard synthesized `Codable`**. Swift's synthesized `Ingredient.init(from:)` calls `Rational.init(from:)`, and Dafny automatically lifts `Valid_Rational` into `Valid_Ingredient`.
3. **Outer struct WITH a cross-field `//@ invariant` (`Recipe`):** Rejects synthesized `Decodable`; decodes an invariant-free nested `private struct Raw: Decodable` DTO and passes it to a total `//@ verify` `Recipe.make(...)` in a 3-line `init(from:)` (while `encode(to:)` remains Swift-synthesized).

```swift
// No extra `//@ invariant` -> standard synthesized `Codable` is ALLOWED.
public struct Ingredient: Equatable, Hashable, Codable, Sendable {
    public let name: String
    public let quantity: Rational          // Validated on decode by `Rational.init(from:)`
    public let gramsPerMl: Rational?       // Optional `Rational` also validated on decode
}

// Cross-field `//@ invariant` -> Raw DTO + total `//@ verify` `Recipe.make`.
//@ invariant baseServings.numerator > 0
//@ invariant ingredients.allSatisfy { $0.quantity.numerator > 0 }
public struct Recipe: Equatable, Hashable, Codable, Sendable {
    public let title: String
    public let baseServings: Rational
    public let ingredients: [Ingredient]

    private init(uncheckedTitle: String, baseServings: Rational, ingredients: [Ingredient]) {
        self.title = uncheckedTitle
        self.baseServings = baseServings
        self.ingredients = ingredients
    }

    //@ verify
    public static func make(
        title: String, baseServings: Rational, ingredients: [Ingredient]
    ) throws(KitchenScaleError) -> Recipe {
        guard baseServings.numerator > 0 else { throw .nonPositiveQuantity }
        var i = 0
        while i < ingredients.count {
            //@ invariant 0 <= i && i <= ingredients.count
            //@ invariant forall(k: int, 0 <= k && k < i ==> ingredients[k].quantity.numerator > 0)
            //@ decreases ingredients.count - i
            guard ingredients[i].quantity.numerator > 0 else { throw .nonPositiveQuantity }
            i += 1
        }
        return Recipe(uncheckedTitle: title, baseServings: baseServings, ingredients: ingredients)
    }

    private struct Raw: Decodable {
        let title: String
        let baseServings: Rational
        let ingredients: [Ingredient]
    }

    // Swift still synthesizes `encode(to:)` for `Recipe` automatically.
    public init(from decoder: any Decoder) throws {
        let raw = try Raw(from: decoder)
        do {
            self = try Recipe.make(title: raw.title, baseServings: raw.baseServings, ingredients: raw.ingredients)
        } catch {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "Invalid recipe: \(error)")
            )
        }
    }
}
```

#### Generated Dafny VCs for `Ingredient` & `Recipe`

```dafny
predicate Valid_Ingredient(v: Ingredient) {
  Valid_Rational(v.quantity)
  && (v.gramsPerMl.Some? ==> Valid_Rational(v.gramsPerMl.value))
}

predicate Valid_Recipe(v: Recipe) {
  Valid_Rational(v.baseServings)
  && |v.ingredients| <= SwiftIntMax
  && (forall i: int :: 0 <= i < |v.ingredients| ==> Valid_Ingredient(v.ingredients[i]))
  && v.baseServings.numerator > 0
  && (forall i: int :: 0 <= i < |v.ingredients| ==> v.ingredients[i].quantity.numerator > 0)
}

// `Raw` decoded its fields via `Rational.init(from:)` and `Ingredient.init(from:)`, so `Recipe_make`
// starts with valid `Rational`/`Ingredient` parameters and proves the cross-field positivity checks.
method Recipe_make(title: SwiftText, baseServings: Rational, ingredients: seq<Ingredient>)
  returns (res: SwiftResult<Recipe, KitchenScaleError>)
  requires Valid_Rational(baseServings)
  requires |ingredients| <= SwiftIntMax
  requires forall i: int :: 0 <= i < |ingredients| ==> Valid_Ingredient(ingredients[i])
  ensures res.Ok? ==> Valid_Recipe(res.value)            // <-- VC proved by Z3

// Downstream consumers automatically assume `Valid_Recipe(recipe)` with no manual `//@ requires`.
method RecipeEngine_scaleByFactor(recipe: Recipe, factor: Rational)
  returns (res: SwiftResult<Recipe, KitchenScaleError>)
  requires Valid_Recipe(recipe)
  requires Valid_Rational(factor)
  ensures res.Ok? ==> Valid_Recipe(res.value)            // <-- VC proved by Z3
```

---

## 2. Why `//@ ensures` Alone Isn't Enough (and Current Status)

KitchenScale's `Rational.swift` **already had** `//@ ensures r.isCanonical` on `Rational.make` and `//@ requires isCanonical` on `negated`/`adding`/`compare` — and still crashed on corrupted JSON `{"numerator":1,"denominator":0}` (`Fatal error: Division by zero`, `exit 133`):

- That was **not** a verifier soundness bug (`//@ requires isCanonical` was simply violated by unverified `AppStore` + `JSONDecoder`).
- `//@ ensures` constrains **one** function; it cannot stop synthesized `Decodable`, `public init(unchecked...)`, or mutable `var` fields from creating invalid instances, and forces every consumer and container (`Ingredient`, `Recipe`, `[Rational]`) to repeat `isCanonical` manually.
- `//@ invariant` promotes a domain invariant to a property of the **type itself** (just like `Int64.min <= x <= Int64.max` for `Int`), making backdoor prevention mechanically checkable.

**Current codebase status:**
- **Loop `//@ invariant`:** implemented ([`annotations.swift:311-320`](../../tools/src/Compiler/annotations.swift#L311-L320)).
- **Struct/enum `//@ invariant`:** not yet implemented (`documentedType` in [`annotations.swift:300-309`](../../tools/src/Compiler/annotations.swift#L300-L309) accepts only `contract` and `extern`).
- **Recursive VC propagation:** mostly built in [`DafnyContext.validity`](../../tools/src/Core/dafny.swift#L74-L140) and [`transform.swift:747`](../../tools/src/Core/transform.swift#L747) (already recurses through `Optional`, `Result`, tuples, single-constructor structs, and arrays into `requires`/`ensures`/`selfOut`/loop locals; needs `Valid_<T>` plus `mathematical` mode, `Set`/`Dictionary` elements/values, and multi-constructor `enum`s).

---

## 3. How We Enforce *Every* Construction & Mutation

To soundly assume `Valid_T(x)` at verified entry points without injecting runtime checks, LemmaSwift must prove that **no safe Swift code anywhere in the program** can construct or mutate a `T` violating `Valid_T`. That is closed-world checkable in Swift via two halves:

### 3.1 Outside the defining module (`swiftc` enforces it)

Require every invariant-bearing nominal `T` to satisfy:
- All stored properties are `let` or `private(set) var` (no `public var`).
- No `@objc` on invariant-bearing `enum`s (C/ObjC can forge raw integers).

Empirically verified on Swift 6.4, `swiftc` itself then blocks every external backdoor:
- External modules **cannot** directly initialize `let`/`private(set)` fields in an extension `init` (`'let' property may not be initialized directly; use "self.init(...)" or "self = ..."`).
- External modules **cannot** mutate stored fields or obtain a `WritableKeyPath` to them.
- External modules **cannot** synthesize `Decodable` (Swift only synthesizes `Decodable` in the same file as `T`'s declaration).

External callers can therefore obtain or modify a `T` **only** via `public` initializers, factories, or `mutating` methods inside the defining module.

### 3.2 Inside the defining module (whole-module SILGen enforces it)

Inside the module (`sources` + `compilationSources`), Swift allows sibling-file extensions, implicit memberwise `init`s, and same-file synthesized `Decodable`. Rather than chasing syntax corner cases, reuse the whole-module `swiftc -emit-silgen -whole-module-optimization` pass already built for `SI-01` ([`DESIGN_STRUCTURAL_EQUALITY_GATE.md`](../DESIGN_STRUCTURAL_EQUALITY_GATE.md), [`sourcekit.swift`](../../tools/src/Compiler/sourcekit.swift)).

In SIL, every function, initializer, extension, synthesized memberwise `init`, and `Decodable.init(from:)` in the module is lowered, and **only two low-level operations** can manufacture or mutate `T`'s stored fields:
- `struct $T (...)` (or `enum $T, #T.<case>` for invariant-bearing enums), and
- writing to `struct_element_addr ... #T.<field>`.

One whole-module SIL audit enforces **two mechanical rules**:

1. **No unverified raw construction or mutation:** Any SIL function in the module that directly constructs `T` (`struct $T` / `enum $T`) or writes a stored field of `T` (`struct_element_addr ... #T.*`) must be either:
   - a **`//@ verify`** declaration (whose Dafny VC proves `Valid_T` on exit, with `//@ invariant` itself checked pure/total before assuming `Valid_T`), or
   - a **`private` memberwise `init`** whose *every* caller in the module's SIL is itself a `//@ verify` declaration (where Dafny checks `Valid_T` at return/call site).
2. **Totality of unverified-reachable producers:** Any `//@ verify` function, initializer, or `mutating` method that constructs or mutates `T` and is reachable from unverified code (`public`/`package`, or referenced by any unverified SIL function such as `init(from:)`) must carry **no explicit caller-side `//@ requires` beyond type invariants** (it must validate raw inputs at runtime and `throw`/return `nil`, like `Rational.make`). Otherwise an unverified caller could violate its `//@ requires` and forge an invalid `T`.

### 3.3 Explicit Trust Boundary

This soundness argument assumes:
- **Safe Swift:** callers do not use `unsafeBitCast`, `UnsafeMutablePointer`, or `withUnsafeMutableBytes` to overwrite raw bytes of `T`.
- **Complete module coverage:** `compilationSources` in `lemmaswift.toml` lists every `.swift` file compiled into the defining Swift module.

---

## 4. Codable and Decodable Boundary Gate

`Codable` / `Decodable` falls directly out of §3 with **zero `Decoder` modeling** and **zero Swift macros**:

- **Why not model `Decoder` (or require macros)?** `Decoder` is an open existential (`any Decoder`) whose implementations (`JSONDecoder`, `PropertyListDecoder`, custom decoders) and `DecodingError.Context` strings are arbitrary untrusted input. From a soundness perspective, a `Decoder` is just an adversarial source of raw Swift primitives; macros break comments-only verification and are rejected by [`NominalBoundaryVisitor`](../../tools/src/Frontend/nominals.swift#L663-L666).
- **`Encodable` (`encode(to:)`) is always allowed:** Encoding is read-only and never emits `struct $T` or field writes. Both Swift-synthesized `encode(to:)` (still synthesized automatically when you only write a custom `init(from:)`) and custom `encode(to:)` pass §3.2 with zero extra VCs.
- **Synthesized `Decodable` is rejected fail-closed on invariant-bearing types:** `swiftc -emit-silgen` emits `sil_witness_table ... T: Decodable` pointing to a compiler-synthesized `init(from:)` that executes `struct $T` directly in an unverified function — caught automatically by §3.2 Rule 1 (even across same-file `extension T: Codable {}`, `typealias`, `#if`, or protocol refinement).
- **Custom `init(from:)` is admitted via delegation (§3.2 Rules 1 & 2):** An unverified `init(from:)` passes iff it contains zero direct `struct $T`/field writes/unchecked `init` calls, performs no unverified post-init mutation, and initializes `self` exclusively by calling a total `//@ verify` `init` or static factory (directly as in Example 1, or via an invariant-free `private struct Raw: Decodable` DTO as in Example 2).
- **Composability:** Outer structs without their own `//@ invariant` (`Ingredient`) and raw-value enums without an explicit `//@ invariant` keep synthesized `Codable` for free, because Swift's synthesized `init(from:)` delegates each field to its validated `init(from:)` / `init?(rawValue:)`.
- **Brownfield escape hatch:** Codebases that cannot edit an existing unverified `Decodable` conformance can opt in with an explicit annotation (e.g., `//@ assume_codable_invariant`) emitting a `lemma {:axiom}` surfaced by `dafny audit` (mirroring `//@ assume_final`).
- **Scope limit (stays in Swift tests):** This proves **invariant soundness** across encode/decode boundaries, not **wire-format fidelity** (JSON key names or `decode(encode(x)) == x` round-tripping). Under `textProfile = "asciiNoCR"`, decoding non-ASCII JSON strings remains governed by the documented `asciiNoCR` caller premise ([`ISSUES.md` §7](../ISSUES.md#7-documented-trust-and-scope-assumptions)).

---

## 5. Phased Implementation Plan & Open Questions

### Phased Rollout

1. **Phase 0 (Near-Term, Non-Breaking):**
   - Land verified `init(...) throws` ([DESIGN_INITIALIZERS.md](../DESIGN_INITIALIZERS.md) Alt 2, `EN-13`) so `try self.init(...)` works directly inside custom `init(from:)`.
   - Optionally emit a boundary warning when a struct has `public` `//@ verify` methods with `//@ requires` on `self` while exposing synthesized `Decodable` or `public` unchecked `init`s.
2. **Phase 1 (Nominal `//@ invariant` + Recursive `Valid_<T>`):**
   - Accept `//@ invariant` on `StructDeclSyntax` / `EnumDeclSyntax` in `annotations.swift`, typecheck via `SpecificationSource`, and wire `Valid_<T>` into `DafnyContext.validity` (including `mathematical` mode, `Set`/`Dictionary`, and multi-constructor `enum`s).
3. **Phase 2 (Whole-Module SILGen Encapsulation & `Decodable` Gate):**
   - Extend the existing SILGen pass in `sourcekit.swift` to enforce §3.1, §3.2 Rules 1–2, and §4 (including `//@ assume_codable_invariant` audit reconciliation and `test-soundness.sh` + `EN-17` runtime JSON corruption tests).

### Open Questions

1. **Generic invariant-bearing types (`struct NonEmpty<T>: Codable`):** Verify SILGen inspection handles conditional witness tables (`extension NonEmpty: Decodable where T: Decodable`) and generic `Self.make(...)` uniformly with concrete structs.
2. **Same-module `internal` unchecked `init`s:** In KitchenScale, sibling file `Units.swift` called `Rational(uncheckedNumerator: 567, uncheckedDenominator: 20)`. Should `internal` unchecked `init`s also be permitted when §3.2 Rule 1 confirms *every* SIL caller across the module is `//@ verify`, or should unchecked `init`s stay strictly `private`?
3. **Phase 0 boundary warning policy:** Should the precondition-only `Codable` warning be on by default or opt-in via `strictBoundaries = true` in `lemmaswift.toml`?
