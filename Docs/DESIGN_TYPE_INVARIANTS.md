# [Proposal] Design: Nominal `//@ invariant` and `Codable`/`Decodable` Boundary Enforcement

> [!NOTE]
> ***Proposal* — Intentionally Not Yet Implemented:** This document is a forward-looking design proposal for a capability that is **not yet implemented** in `tools/` on purpose. It is staged here for design review before any implementation begins; see [SUBSET.md](SUBSET.md) for what `lemmaswift` accepts today.

> **Status:** *Proposal* (intentionally not yet implemented — requires review before implementation)  
> **Tracks:** [`ISSUES_FROM_STUDY.md` `KS-09`](ISSUES_FROM_STUDY.md#ks-09-struct-level--invariant-and-verified-codable-deserialization-boundaries), [`ISSUES.md` `EN-13`](ISSUES.md#en-13-throwing-initializers-custom-subscripts-property-observers-and-higher-order-closures)  
> **Motivating Case Studies:** KitchenScale (`Rational.isCanonical`, `PositiveRational`, `Recipe.isValid`, `MealPlan` / `CookingSchedule` persistence boundaries)  
> **Related Docs:** [DESIGN_INITIALIZERS.md](DESIGN_INITIALIZERS.md), [DESIGN_STRUCTURAL_EQUALITY_GATE.md](DESIGN_STRUCTURAL_EQUALITY_GATE.md), [DESIGN_SWIFT_CHECKED.md](DESIGN_SWIFT_CHECKED.md), [DESIGN_BROWNFIELD_IOS.md](DESIGN_BROWNFIELD_IOS.md), [DESIGN_CUSTOM_EQUATABLE.md](DESIGN_CUSTOM_EQUATABLE.md)  
> **Primary Files:** [`tools/src/annotations.swift`](../tools/src/annotations.swift), [`tools/src/nominals.swift`](../tools/src/nominals.swift), [`tools/src/sourcekit.swift`](../tools/src/sourcekit.swift), [`tools/src/types.swift`](../tools/src/types.swift), [`tools/src/resolve.swift`](../tools/src/resolve.swift), [`tools/src/dafny.swift`](../tools/src/dafny.swift)

---

## Concrete Walkthrough: How Verification Conditions Work in Practice

Before diving into the full specification below, two concrete examples show how **Dafny verification conditions (VCs)** and **LemmaSwift's frontend/SILGen gate** work together end-to-end.

The core split is simple:
1. **Dafny VCs** prove that your verified constructors/factories **always** establish the type invariant for *every possible* decoded input (or fail closed by throwing / returning `nil`).
2. **LemmaSwift's frontend/SILGen gate** proves that `Codable`/`Decodable` (and any unverified Swift code in the module) **cannot bypass** those verified constructors.

### Example 1: Invariant-Bearing Value Type (`Rational`) and Its Verification Conditions

#### Swift source
```swift
//@ invariant denominator > 0
//@ invariant numerator >= -9_223_372_036_854_775_807
//@ invariant Rational.gcd(Rational.absSafe(numerator), denominator) == 1
public struct Rational: Equatable, Hashable, Codable, Sendable {
    public let numerator: Int
    public let denominator: Int

    private enum CodingKeys: String, CodingKey {
        case numerator, denominator
    }

    // Private unchecked constructor: only callable inside `//@ verify` members of Rational.
    private init(uncheckedNumerator: Int, uncheckedDenominator: Int) {
        self.numerator = uncheckedNumerator
        self.denominator = uncheckedDenominator
    }

    // Verified factory: NO `//@ requires` — total over EVERY (Int, Int)!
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

    // Unverified Decodable boundary: extracts raw Ints, then delegates to `Rational.make`.
    // Note: Swift STILL synthesizes `encode(to:)` automatically for `Codable`!
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let n = try c.decode(Int.self, forKey: .numerator)
        let d = try c.decode(Int.self, forKey: .denominator)
        do {
            self = try Rational.make(n, d)   // <-- ONLY way `self` is initialized
        } catch {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "Invalid \(n)/\(d)")
            )
        }
    }
}
```

#### Generated Dafny verification conditions
From the `//@ invariant` lines, LemmaSwift emits a predicate and attaches VCs automatically to every verified producer and consumer of `Rational` (and **no** Dafny method is emitted for `init(from:)`):

```dafny
predicate Valid_Rational(v: Rational) {
  v.denominator > 0
  && v.numerator >= -9223372036854775807
  && Rational_gcd(Rational_absSafe(v.numerator), v.denominator) == 1
}

// Producer VC: NO extra `requires` — must hold for ALL 64-bit Int pairs,
// including (1, 0), (2, 4), (Int.min, 1), (-5, -10).
method Rational_make(numerator: SwiftInt, denominator: SwiftInt)
  returns (res: SwiftResult<Rational, KitchenScaleError>)
  ensures res.Ok? ==> Valid_Rational(res.value)          // <-- VC proved by Z3!

// Consumer VC: `Valid_Rational(self)` is assumed on entry, proved on exit.
method Rational_negated(self: Rational) returns (res: Rational)
  requires Valid_Rational(self)                          // <-- Assumed automatically
  ensures Valid_Rational(res)                            // <-- VC proved by Z3!
```

#### How each failure mode gets caught in practice

| Bug you might introduce | Caught by | Why |
| --- | --- | --- |
| Delete custom `init(from:)` (use synthesized `Decodable`) | **Frontend / SILGen** | `sil_witness_table Rational: Decodable` resolves to compiler-synthesized `init(from:)` → **rejected** |
| Write `init(from:)` assigning `self.numerator = n; self.denominator = d` or calling `private init(unchecked...)` | **Frontend / SILGen** | `init(from:)` directly constructs `Rational` instead of delegating to a `//@ verify` producer → **rejected** |
| Make `init(from:)` call a verified `make(n, d)` that carries `//@ requires d != 0` | **Frontend** | Delegated target has an explicit `//@ requires` that `JSONDecoder` could violate → **rejected** |
| Forget `if denominator == 0`, `Int.min`, or `gcd` reduction inside `Rational.make` | **Dafny VC** | `ensures res.Ok? ==> Valid_Rational(res.value)` **fails in Z3** |
| Decode corrupted JSON `{"numerator":1,"denominator":0}` at runtime | **Runtime `DecodingError`** | `init(from:)` must call `Rational.make(1, 0)`, which is proven to throw instead of returning `Ok` |

---

### Example 2: Full `Codable` (`Encodable` + `Decodable`) Across Nested & Composite Types

In a real iOS app (like KitchenScale's `PersistedAppState` saving recipes to JSON), three `Codable` cases appear side by side — and each needs the minimum ceremony required for soundness:

1. **`Encodable` (`encode(to:)`):** Read-only; cannot forge or mutate an invalid value. Both Swift-synthesized `encode(to:)` (Swift still synthesizes `encode(to:)` automatically even when you write a custom `init(from:)`) and custom `encode(to:)` are accepted with **zero extra Dafny VCs**.
2. **Outer `Codable` struct with NO extra `//@ invariant` of its own (`Ingredient`):** Keeps **100% standard synthesized `Codable`**. Swift's synthesized `Ingredient.init(from:)` calls `Rational.init(from:)`, so decoding an invalid quantity fails cleanly; Dafny lifts `Valid_Rational` into `Ingredient` automatically.
3. **Outer `Codable` struct WITH its own cross-field `//@ invariant` (`Recipe`):** Rejects synthesized `Decodable`, uses a nested invariant-free `private struct Raw: Decodable` DTO + a 3-line `init(from:)` calling a total `//@ verify` `Recipe.make(...)`, and still gets Swift-synthesized `encode(to:)` (or custom `encode(to:)`).

#### Swift source
```swift
// Case 2: No extra `//@ invariant` on Ingredient itself -> synthesized `Codable` is ALLOWED!
public struct Ingredient: Equatable, Hashable, Codable, Sendable {
    public let name: String
    public let quantity: Rational          // Already validated by `Rational.init(from:)`!
    public let gramsPerMl: Rational?       // Optional `Rational` also validated on decode!
}

// Case 3: Cross-field `//@ invariant` on Recipe -> custom `init(from:)` via Raw DTO + `Recipe.make`.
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

    // Total `//@ verify` factory: NO explicit `//@ requires` (only automatic `Valid_Rational`
    // and `Valid_Ingredient` from its parameter types!).
    //@ verify
    public static func make(
        title: String,
        baseServings: Rational,
        ingredients: [Ingredient]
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

    // Invariant-free DTO: allowed to use synthesized `Decodable`, whose fields still invoke
    // `Rational.init(from:)` and `Ingredient.init(from:)`!
    private struct Raw: Decodable {
        let title: String
        let baseServings: Rational
        let ingredients: [Ingredient]
    }

    // Admitted by the Delegation Gate: decodes `Raw`, delegates solely to total `Recipe.make`.
    // Swift still synthesizes `encode(to:)` directly from `Recipe`'s stored properties (or you can
    // write a custom `encode(to:)` — either is sound because encoding never constructs a `Recipe`).
    public init(from decoder: any Decoder) throws {
        let raw = try Raw(from: decoder)
        do {
            self = try Recipe.make(
                title: raw.title,
                baseServings: raw.baseServings,
                ingredients: raw.ingredients
            )
        } catch {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "Invalid recipe: \(error)")
            )
        }
    }
}
```

#### Generated Dafny verification conditions for `Ingredient` & `Recipe`
```dafny
// Lifted automatically for `Ingredient` (no manual annotation needed on `Ingredient`):
predicate Valid_Ingredient(v: Ingredient) {
  Valid_Rational(v.quantity)
  && (v.gramsPerMl.Some? ==> Valid_Rational(v.gramsPerMl.value))
}

// Combines `Recipe`'s own `//@ invariant` with recursive field validity:
predicate Valid_Recipe(v: Recipe) {
  Valid_Rational(v.baseServings)
  && |v.ingredients| <= SwiftIntMax
  && (forall i: int :: 0 <= i < |v.ingredients| ==> Valid_Ingredient(v.ingredients[i]))
  && v.baseServings.numerator > 0
  && (forall i: int :: 0 <= i < |v.ingredients| ==> v.ingredients[i].quantity.numerator > 0)
}

// Producer VC on `Recipe.make`:
// Parameter types ALREADY guarantee `Valid_Rational(baseServings)` and every `Valid_Ingredient`,
// because `Raw.init(from:)` decoded them through `Rational.init(from:)` and `Ingredient.init(from:)`.
// Dafny proves that `Recipe.make` checks the remaining positivity invariants before returning `Ok`.
method Recipe_make(title: SwiftText, baseServings: Rational, ingredients: seq<Ingredient>)
  returns (res: SwiftResult<Recipe, KitchenScaleError>)
  requires Valid_Rational(baseServings)
  requires |ingredients| <= SwiftIntMax
  requires forall i: int :: 0 <= i < |ingredients| ==> Valid_Ingredient(ingredients[i])
  ensures res.Ok? ==> Valid_Recipe(res.value)            // <-- VC proved by Z3!

// Consumer VC on any downstream verified method taking a `Recipe` (e.g., scaling):
// No manual `//@ requires recipe.isValid` needed — guaranteed even for JSON-decoded recipes!
method RecipeEngine_scaleByFactor(recipe: Recipe, factor: Rational)
  returns (res: SwiftResult<Recipe, KitchenScaleError>)
  requires Valid_Recipe(recipe)                          // <-- Assumed automatically
  requires Valid_Rational(factor)                        // <-- Assumed automatically
  ensures res.Ok? ==> Valid_Recipe(res.value)            // <-- VC proved by Z3!
```

#### What `Codable` enforcement proves — and what stays in unit tests
- **Proved by LemmaSwift + Dafny:** **Invariant soundness across encode/decode boundaries.** Neither `JSONEncoder().encode(recipe)` nor `JSONDecoder().decode(Recipe.self, from: corruptedData)` can ever produce a `Rational` with `denominator == 0` / `Int.min` or a `Recipe` with non-positive servings/quantities that could crash verified methods.
- **Not proved by Dafny (stays in Swift tests):** **Wire-format fidelity** — e.g., that JSON key `"baseServings"` matches your schema or that `JSONDecoder().decode(Recipe.self, from: JSONEncoder().encode(r)) == r`.

---

## 1. Problem & Motivation

Today, LemmaSwift enforces type-level validity invariants only for built-in modeled types (`SwiftInt` bounds under `swiftChecked`, fixed-width integer bounds, `SwiftData` slice bounds, `asciiNoCR` text premises). User-defined `struct` and `enum` types carry no type-level invariant in Dafny; domain invariants must be repeated as method preconditions (`//@ requires isCanonical`, `//@ requires recipe.isValid`).

The KitchenScale A/B study ([`ISSUES_FROM_STUDY.md` §2](ISSUES_FROM_STUDY.md#2-the-safety-paradox-where-plain-swift-was-actively-safer-than-lemmaswift), [`KS-09`](ISSUES_FROM_STUDY.md#ks-09-struct-level--invariant-and-verified-codable-deserialization-boundaries)) exposed why precondition-only verification is brittle at real application boundaries:

- **Preconditions protect only verified callers.** Unverified SwiftUI views, disk persistence (`JSONDecoder`), network layers, and external modules are not checked by Dafny.
- **Encapsulation and verification must compose additively.** In KitchenScale, Plain Swift made invalid rationals unrepresentable via `private init(uncheckedNumerator:denominator:)`, `PositiveRational`, and a validated custom `Codable` `init(from:)`. In contrast, the verified LemmaSwift core exposed `public init(uncheckedNumerator:uncheckedDenominator:)` + synthesized `Codable` and relied on `//@ requires isCanonical`. Feeding corrupted JSON `{"numerator": 1, "denominator": 0}` into `JSONDecoder` succeeded silently and crashed verified `swiftChecked` methods (`compare(to:)`, `adding`, `negated()`) with `Fatal error: Division by zero` / `SIGTRAP` (`exit 133`) despite **0 `dafny audit` findings**.
- **Existing frontend note:** [`nominals.swift`](../tools/src/nominals.swift) (`NominalBoundaryVisitor`, `memberwiseFields`) already permits `private init(unchecked...)` alongside an unverified custom `init(from:)` on a verified struct. What pushed users into the trap was (a) lack of verified `init(...) throws` ([`extract.swift:178-182`](../tools/src/extract.swift#L178-L182), [DESIGN_INITIALIZERS.md](DESIGN_INITIALIZERS.md)), (b) no struct-level `//@ invariant` that makes Swift encapsulation enforceable, and (c) Swift's silent synthesis of `public init(from:)` whenever `: Codable` / `: Decodable` is declared.

---

## 2. Core Soundness Requirements for Type Invariants

Adding a nominal-level `//@ invariant P` changes LemmaSwift's soundness contract: Dafny will **assume** `P(x)` for every value `x: T` entering a verified function or method (including values constructed by unverified callers outside the verified core).

That assumption is **sound if and only if no unverified Swift code can construct or mutate an instance of `T` that violates `P`** (outside explicitly unsafe Swift primitives such as `UnsafeMutablePointer`, which are always outside the safe-Swift trust boundary).

### Complete Inventory of Swift Construction & Mutation Backdoors

For a nominal type `T` carrying `//@ invariant P`, every one of the following Swift paths can forge an invalid `T` unless closed:

| # | Swift Backdoor | Scope Where It Can Fire | Required Soundness Closure |
| --- | --- | --- | --- |
| 1 | **Mutable stored `var` properties** (`public var` / `internal var`) | External modules (`public`) or same module (`internal`) | Stored properties on `T` must be `let` or `private(set)` (with no unverified mutating writes to them anywhere in the module). |
| 2 | **Implicit synthesized memberwise `init`** | Same module (whenever `T` has no explicit `init` in its body) | Disallowed on invariant-bearing structs; `T` must declare explicit initializers. |
| 3 | **Unverified explicit `init`s** (including `init`s in same-module extensions / `compilationSources`) | Same module or external modules (`public`) | Every reachable `init` of `T` must either be `//@ verify` (proving `P`) or satisfy the delegation gate (§4.3). `private` unchecked memberwise `init`s may exist only if every call site in the defining file is inside a `//@ verify` member of `T`. |
| 4 | **Synthesized `Decodable` (`Codable`) `init(from:)`** | **Any caller, including external modules (`public`)** — even when all stored properties are `let` and all explicit `init`s are `private`! | Must be **rejected fail-closed** via the SILGen witness-table oracle (§4.2). |
| 5 | **Unverified custom `init(from:)`** | **Any caller (`public`)** | Must satisfy the **Verified-Factory Delegation Gate** (§4.3) or carry an audited escape hatch (§4.5). |
| 6 | **Unverified `mutating` methods / setters** in same-module extensions or `compilationSources` | Same module or external modules (`public`) | Any `mutating` method or `set` accessor on `T` that writes stored fields or assigns `self` must be `//@ verify` (preserving `P`) or delegate exclusively to verified methods. |

> **Verified Swift 6.4 cross-module guarantee:** Empirically checked with `swiftc`, a downstream module importing `public struct T` with `public let` stored properties **cannot** assign `self.field = ...` in a cross-module extension `init` (`error: 'let' property '...' may not be initialized directly; use "self.init(...)" or "self = ..." instead`) and **cannot** synthesize `Decodable` in a different file. Therefore, closing backdoors #1–#6 across the defining module's `compilationSources` is **sufficient** to protect `T` against arbitrary external Swift callers (SwiftUI, app targets, tests).

---

## 3. Proposed Design: Nominal `//@ invariant`

### 3.1 Annotation Syntax & Purity

Allow one or more `//@ invariant <expr>` clauses attached directly to a `struct` or `enum` declaration:

```swift
//@ invariant denominator > 0
//@ invariant numerator >= -9_223_372_036_854_775_807
//@ invariant Rational.gcd(Rational.absSafe(numerator), denominator) == 1
public struct Rational: Equatable, Hashable, Codable, Sendable {
    public let numerator: Int
    public let denominator: Int
    ...
}
```

- Each `//@ invariant` expression is typechecked by `swiftc` inside a synthesized `SpecificationSource` helper method on `Self` (`func __lemma_inv(...) -> Bool`), so it may reference stored properties, `//@ pure` computed properties/methods (e.g., `//@ invariant isCanonical`), and `forall`/`exists` quantifiers.
- All expressions referenced by a nominal `//@ invariant` must be pure and total under the fields' base Swift types (before assuming the nominal invariant itself — preventing circular self-justification where evaluating `P(self)` assumes `P(self)` to avoid division by zero or overflow).
- Multiple `//@ invariant` clauses conjoin in declaration order into a single Dafny predicate `Valid_<T>(v: T): bool`.

### 3.2 Dafny Lowering & Recursive Propagation

Integrate `Valid_<T>` into the existing recursive validity infrastructure ([`DESIGN_SWIFT_CHECKED.md`](DESIGN_SWIFT_CHECKED.md), [`DafnyContext.validity`](../tools/src/dafny.swift#L74-L140) and [`transform.swift:747`](../tools/src/transform.swift#L747)):

> **Current codebase status:** Loop `//@ invariant` is implemented ([`annotations.swift:311-320`](../tools/src/annotations.swift#L311-L320)), whereas struct/enum `//@ invariant` is **not yet implemented** (`documentedType` in [`annotations.swift:300-309`](../tools/src/annotations.swift#L300-L309) only accepts `contract` and `extern`, rejecting nominal `//@ invariant` as an orphan specification). However, `DafnyContext.validity` in [`dafny.swift:74-140`](../tools/src/dafny.swift#L74-L140) already implements recursive validity propagation for `Optional`, `Result`, tuples, single-constructor structs, and arrays across function `requires`/`ensures`, `mutating` `selfOut`, and loop locals; extending it for nominal `//@ invariant` adds `Valid_<T>` predicates plus recursion in `mathematical` mode, `Set`/`Dictionary` elements/values, and multi-constructor `enum`s.

1. **Nested containers & composite types:** Just like `SwiftData`, `Valid_<T>` propagates recursively through `T?`, `[T]`, `Set<T>`, `Dictionary<K, T>`, tuples, `Result<T, E>`, `enum` payloads, and outer `struct` fields containing `T`.
2. **Assumed at verified entry points:** For every `//@ verify` function, method, computed property, and initializer, every input parameter (and `self_in` on instance/`mutating` methods) whose type transitively contains `T` receives an automatic `requires Valid_<T>(...)`.
3. **Proved at verified exit points:** Every `//@ verify` initializer, static factory, function, and `mutating` method returning or mutating a type containing `T` receives an automatic `ensures Valid_<T>(...)`.
4. **Loop-carried locals:** Initialized mutable locals of type `T` receive automatic loop validity invariants, matching existing `SwiftData` / `SwiftInt` handling.

### 3.3 Internal Unchecked Construction & Interaction with `DESIGN_INITIALIZERS.md`

- A struct `T` with `//@ invariant` needs an internal way for its own `//@ verify` factories and methods (`make`, `negated`, `reciprocal`, `adding`) to construct `T` once they have proved `P`:
  - Allow a `private init(...)` matching `memberwiseFields` ([`nominals.swift:886-927`](../tools/src/nominals.swift#L886-L927)) on `T` **provided** every call site of that `private init` in the file is inside a `//@ verify` declaration of `T` (which must prove `Valid_<T>(\result)` on exit — or immediately assert `Valid_<T>(v)` at the call site).
  - Unverified code in the same file (including `init(from:)` and `compilationSources`) is **forbidden** from calling that `private init`.
- Combining `//@ invariant` with unified throwing initializers (`init(...) throws`, Alternative 2 in [DESIGN_INITIALIZERS.md](DESIGN_INITIALIZERS.md)) lets idiomatic Swift structs avoid unchecked constructors altogether where desired:
  ```swift
  //@ verify
  public init(numerator: Int, denominator: Int) throws(KitchenScaleError) { ... }
  ```
  Dafny automatically checks that every non-throwing return path satisfies `Valid_Rational(self)`.

---

## 4. Codable and Decodable Boundary Gate

> **Key Principle:** `LemmaSwift` should **not** model `Swift.Decoder`, `KeyedDecodingContainer`, `CodingKey`, or `JSONDecoder` in Dafny. Instead, `Decodable` (and `Codable`) must be enforced as an **untrusted construction boundary** whose only job is to hand raw decoded inputs to a verified constructor or factory.

### 4.1 Why Not Model `Decoder` or Require Macros?

1. **`Decoder` is an open existential (`any Decoder`):** Real apps plug in `JSONDecoder`, `PropertyListDecoder`, SQLite/GRDB decoders, custom key/date strategies, or adversarial untrusted JSON. Modeling `Decoder` in Dafny would add a large, fragile trusted computing base for zero verification benefit — from a soundness standpoint, a `Decoder` is simply an arbitrary source of raw Swift primitive values (`Int`, `String`, `Bool`, arrays, etc.).
2. **No Swift macros (`@ValidatedCodable`):** Requiring a runtime macro library violates LemmaSwift's comments-only, zero-dependency design ([`DESIGN_BROWNFIELD_IOS.md`](DESIGN_BROWNFIELD_IOS.md)), and [`NominalBoundaryVisitor`](../tools/src/nominals.swift#L663-L666) intentionally rejects declaration macros (`MacroExpansionDeclSyntax`) because macro expansions can alter stored shapes or witnesses.
3. **`Encodable` is not a soundness risk:** `encode(to:)` only reads an already-valid `self` and cannot fabricate a new instance of `T`. Only `Decodable` (directly or via `Codable`) constructs values of `T`.

### 4.2 Rejecting Synthesized `Decodable` via the SILGen Witness-Table Oracle

Syntactic checks on the struct header alone are insufficient: in Swift, `Decodable` synthesis can be introduced via same-file `extension T: Codable {}`, `typealias` extensions, `#if` blocks, or protocol refinement (`protocol Persistable: Codable {}`).

Reuse the existing lazy `swiftc -emit-silgen -whole-module-optimization` witness-table oracle built for `SI-01` ([`DESIGN_STRUCTURAL_EQUALITY_GATE.md`](DESIGN_STRUCTURAL_EQUALITY_GATE.md), [`types.swift:349`](../tools/src/types.swift#L349)):

- `swiftc -emit-silgen` emits a `sil_witness_table ... T: Decodable` whose `#Decodable.init!allocator` witness thunk (`...TW`) dispatches to the concrete `T.init(from:)` symbol.
- For any nominal `T` carrying `//@ invariant`:
  1. If `T` has **no** `Decodable` witness table in SILGen: no `Decodable` boundary exists (pass).
  2. If `T` **has** a `Decodable` witness table whose resolved `init(from:)` has **no user-authored `InitializerDeclSyntax`** in the module (i.e., compiler-synthesized `Decodable`), or whose SIL body directly executes `struct $T` / `enum $T` construction from decoded fields: **reject fail-closed** with a clear diagnostic explaining that synthesized `Decodable` bypasses `T`'s `//@ invariant`.
  3. If `T` has a user-authored custom `init(from decoder: any Decoder) throws`: validate it with the **Verified-Factory Delegation Gate** (§4.3).

### 4.3 The Verified-Factory Delegation Gate for Custom `init(from:)`

A custom unverified `init(from decoder: any Decoder) throws` on an invariant-bearing nominal `T` is **admitted with zero axioms and zero `Decoder` modeling** iff all four boundary conditions hold (checked across SwiftSyntax + SourceKit + SILGen):

1. **No direct raw construction of `T`:** The SIL body of `T.init(from:)` contains **zero** direct `struct $T` / `enum $T` construction instructions (and no direct writes to stored properties `self.field = ...`) and **zero** calls to unverified initializers of `T` (including any `private init(unchecked...)`).
2. **Delegation exclusively to verified constructors/factories:** Every initialization of `self` in `init(from:)` delegates either to:
   - a `//@ verify` initializer of `T` (`try self.init(...)` / `guard let ...`), or
   - a whole-`self` assignment `self = <call>` whose RHS is a call to a `//@ verify` static factory / function returning `T` (or `T?` unwrapped before assignment).
3. **Total / precondition-free verified target:** The delegated `//@ verify` initializer or static factory must have **no explicit caller-side `//@ requires` clauses** (its only Dafny preconditions are the base Swift types and any verified `//@ invariant`s of its parameter types).
   - *Why this is essential:* If `init(from:)` delegated to a verified `init` carrying `//@ requires denominator != 0`, an adversarial `Decoder` could pass `0` and violate that precondition! Requiring an empty explicit `//@ requires` guarantees the verified factory validates all raw decoded inputs fail-closed (returning `nil` or throwing an error on invalid data) and proves `Valid_<T>(\result)` on every normal return.
4. **No unverified post-initialization mutation:** After `self` is initialized, `init(from:)` performs no unverified writes to stored fields of `self` and calls no unverified `mutating` methods on `self`.

**Soundness argument:** Because `swiftc`'s own definite-initialization analysis guarantees `init(from:)` cannot return normally without initializing `self`, and conditions 1–4 ensure the only value `self` can hold upon normal return is the output of a total `//@ verify` producer proven to establish `Valid_<T>`, **no `Decoder` implementation — even a buggy or malicious one — can produce an instance of `T` violating `//@ invariant`**.

#### Idiomatic Direct Delegation (Matching Plain Swift)

```swift
// Unverified boundary method — admitted by the Verified-Factory Delegation Gate:
public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let num = try container.decode(Int.self, forKey: .numerator)
    let den = try container.decode(Int.self, forKey: .denominator)
    do {
        // Total `//@ verify` factory (zero `//@ requires`, proves `Valid_Rational(\result)`):
        self = try Rational.make(num, den)
        // Or, once EN-13 `init(...) throws` lands:
        // try self.init(numerator: num, denominator: den)
    } catch {
        throw DecodingError.dataCorrupted(
            DecodingError.Context(
                codingPath: decoder.codingPath,
                debugDescription: "Invalid rational \(num)/\(den)"
            )
        )
    }
}
```

### 4.4 Composability & Idiomatic Patterns

1. **Outer `Codable` structs stay boilerplate-free:**
   - Suppose `Rational` (`//@ invariant isCanonical`) and `PositiveRational` (`//@ invariant rawValue.isPositive`) implement validated `init(from:)`.
   - An outer struct `struct Ingredient: Codable` containing `let quantity: PositiveRational` that declares **no extra `//@ invariant` of its own** can continue to use **normal synthesized `Codable`**. Swift's synthesized `Ingredient.init(from:)` invokes `PositiveRational.init(from:)`, automatically preserving every nested type invariant with zero manual `CodingKeys`.
2. **The Raw DTO Pattern for Complex Invariant-Bearing Structs:**
   - As illustrated in **Example 2** at the top of this document (`Recipe`), when an outer struct carries a cross-field `//@ invariant`, declare a nested invariant-free `private struct Raw: Decodable` (which uses synthesized `Decodable`) and pass it to a total `//@ verify` factory in a 3-line `init(from:)`. `Raw` has no `//@ invariant` (so synthesized `Decodable` is allowed on `Raw`), while `Recipe.init(from:)` passes the Delegation Gate (§4.3) cleanly because `Recipe.make(...)` is total and `//@ verify`.
3. **Raw-Value Enums:**
   - Swift's synthesized `Decodable` for raw-value enums (`enum CulinaryUnit: String, Codable`) delegates to `init?(rawValue:)` and throws `DecodingError.dataCorrupted` for unknown values. Thus synthesized `Decodable` on enums without an explicit `//@ invariant` is already safe; an enum that adds an explicit `//@ invariant` restricting allowed cases/payloads still goes through §4.2–§4.3.
4. **Interaction with `textProfile = "asciiNoCR"`:**
   - Under `textProfile = "asciiNoCR"`, decoding arbitrary JSON `String`s can still introduce non-ASCII characters or `\r`, which remains covered by the documented `asciiNoCR` caller premise ([`ISSUES.md` §7](ISSUES.md#7-documented-trust-and-scope-assumptions)). Apps that persist arbitrary user text should keep `textProfile = "opaque"` on persisted models (or use per-file text profiles once `KS-11` lands).

### 4.5 Explicit Brownfield Escape Hatch (`dafny audit`)

If a brownfield iOS codebase cannot modify an existing unverified `init(from:)` or synthesized `Codable` conformance on a type with `//@ invariant`, LemmaSwift should never silently trust it. Instead, require an explicit opt-in annotation on the nominal or `init(from:)` (e.g., `//@ assume_codable_invariant` or `//@ extern` on `init(from:)`) that emits an explicit `lemma {:axiom} <Type>_assume_decodable_invariant()` surfaced by `dafny audit` and reconciled by `auditStagedModule` (mirroring `//@ assume_final` for stateless classes in [`DESIGN_BROWNFIELD_IOS.md` §7](DESIGN_BROWNFIELD_IOS.md#7-initializers-initinit-raw-value-enums-fallthrough--stateless-class-owners)).

---

## 5. Near-Term Boundary Diagnostics (Before Full `//@ invariant`)

Even before implementing full struct-level `//@ invariant`, two small, high-ROI steps immediately reduce the KitchenScale boundary hazard:

1. **Prioritize verified `init(...) throws`** ([DESIGN_INITIALIZERS.md](DESIGN_INITIALIZERS.md) Alternative 2, `EN-13`), eliminating the primary ergonomic reason KitchenScale used `public init(uncheckedNumerator:uncheckedDenominator:)` instead of `public init(numerator:denominator:) throws` + `private init(unchecked...)`.
2. **Emit an opt-in or default boundary warning** whenever a nominal `T` has:
   - at least one `public` `//@ verify` method with a `//@ requires` clause referencing `self` (such as `//@ requires isCanonical`), **and**
   - either synthesized `Decodable` (via `Codable`/`Decodable`) or a `public` unverified initializer.
   This alerts engineers before shipping that unverified Swift callers or `JSONDecoder` can bypass the verified preconditions at runtime, while remaining completely backward-compatible with existing verified workspaces.

---

## 6. Phased Implementation Plan & Open Questions

### Phased Rollout

1. **Phase 0 (Near-Term, Zero Breaking Changes):**
   - Document the custom `init(from:)` + `private init` pattern in [DESIGN_BROWNFIELD_IOS.md](DESIGN_BROWNFIELD_IOS.md) and ship `init(...) throws` ([DESIGN_INITIALIZERS.md](DESIGN_INITIALIZERS.md) Alt 2).
   - Add the non-fatal boundary warning (§5) for `public` precondition-guarded structs exposing synthesized `Decodable` or `public` unchecked `init`s.
2. **Phase 1 (Core Nominal `//@ invariant` + Encapsulation Gate):**
   - Parse `//@ invariant` on `struct`/`enum` in `annotations.swift`, typecheck via `SpecificationSource`, and wire `Valid_<T>` into `dafny.swift`'s recursive validity propagation.
   - Enforce module-wide encapsulation checks (backdoors #1–#3, #6 in §2) via `NominalCatalog` + SILGen.
3. **Phase 2 (`Decodable` Boundary Gate):**
   - Extend `SwiftCompiler.emitWitnessTableEvidence` ([`sourcekit.swift`](../tools/src/sourcekit.swift)) to inspect `sil_witness_table ... T: Decodable` and `T.init(from:)` SIL bodies.
   - Reject synthesized `Decodable` on invariant-bearing types (§4.2), admit custom `init(from:)` satisfying the Verified-Factory Delegation Gate (§4.3), and add the audited `dafny audit` escape hatch (§4.5).
   - Add positive and negative soundness tests in `tools/test-soundness.sh` (including synthesized `Codable`, same-file `extension T: Codable {}`, `init(from:)` delegating to a precondition-bearing vs. total factory, Raw DTO pattern, and compiled-Swift JSON corruption probes per `EN-17`).

### Open Questions

1. **Generic invariant-bearing types (`struct NonEmpty<T>: Codable`):** When `NonEmpty<T>` has `//@ invariant !elements.isEmpty` and a conditional `extension NonEmpty: Decodable where T: Decodable`, SILGen emits a conditional witness table `sil_witness_table ... NonEmpty<T>: Decodable`. Confirm whether the delegation gate handles generic `Self.make(...)` calls uniformly with concrete structs.
2. **Same-module `internal` helper initializers:** In KitchenScale, `Units.swift` called `Rational(uncheckedNumerator: 567, uncheckedDenominator: 20)` from a sibling file inside the same verified module. Should `internal init(unchecked...)` be permitted if *every* call site across all `compilationSources` in the module is inside a `//@ verify` function (which must assert/prove `Valid_<T>` at the call site), or should unchecked `init`s be strictly `private` to the defining file?
3. **Precondition-only warning noise:** For brownfield codebases that intentionally use `//@ requires` as caller documentation on `Codable` structs without wanting encapsulation, should the §5 warning be on by default (suppressible per type) or enabled via a workspace flag such as `strictBoundaries = true`?
