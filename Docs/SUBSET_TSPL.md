# TSPL Coverage & Scope Map

This document maps the 29 Language Guide chapters of
[*The Swift Programming Language* (TSPL)](https://docs.swift.org/latest/documentation/the-swift-programming-language)
against LemmaSwift's current **Value-Semantics Core** (see [SUBSET.md](SUBSET.md) for the authoritative
specification of accepted forms and proof models).

LemmaSwift does **not** aim to verify all of Swift. Its goal is a sound, ergonomic,
value-oriented core for pure domain logic (state machines, reducers, parsers, scoring kernels,
rate limiters, data structures) while leaving UI, I/O, concurrency, and reference graphs
outside the verified boundary.

## Legend

- **Supported** — Core chapter features are in the current `tools/` verifier.
- **Partial** — A principled value-semantics slice is supported; remaining features are either
  candidate future slices or excluded.
- **Not yet** — Not currently supported; candidate slice or open decision.
- **Out of scope** — Intentionally excluded from LemmaSwift's verification boundary.
- **`?`** — Open scope/priority question for review.

---

## Chapter-at-a-Glance Matrix

| # | TSPL Chapter | Current | Target Direction | Needs Review (`?`) |
|---|---|---|---|---|
| 1 | The Basics | Supported | Core value types, fixed-width ints & optionals | `Double`/`Float`? |
| 2 | Basic Operators | Supported | Standard value, checked, range & bitwise ops | Unary `+`? Tuple `<`/`>`? |
| 3 | Strings and Characters | Partial | `String` (`asciiNoCR` + `Character`/`String.Index`/radix & `opaque`) | Extra text profiles? Interpolation? |
| 4 | Collection Types | Supported | `Array`/`ArraySlice`, `Set`, `Dictionary`, `Foundation.Data` | Extra mutating collection APIs? |
| 5 | Control Flow | Partial | Structured control flow, tuple `switch`, `if case`, `fallthrough`, `for \index` | `Int`/`String`/range `switch`? `where`? `repeat`? `defer`? |
| 6 | Functions | Partial | Value functions, default params, local non-capturing `func`, recursion | `inout`? |
| 7 | Closures | Partial | Pure stdlib combinators (`map`, `compactMap`, `filter`, `reduce`, `zip.map`, `merging`, …) | `sorted(by:)`? Non-escaping HOFs? |
| 8 | Enumerations | Supported | Algebraic sums, recursive, raw-value `.rawValue`/`init?(rawValue:)` | `CaseIterable`? |
| 9 | Structures and Classes | Partial | `struct` + stateless `class` `static func` & nested value types | Mutable `class` stays out of scope |
| 10 | Properties | Partial | Stored, defaults, `static let`, verified/extern computed getters | Computed `set`? Key paths? |
| 11 | Methods | Supported | Instance, `static`, `mutating` (`\old(...)`, `self = ...`) | `callAsFunction`? |
| 12 | Subscripts | Partial | Built-in `Array`/`Dictionary`/`Data`/`String.Index` | Read-only user-defined `subscript`? |
| 13 | Inheritance | Out of scope | Out of scope (class-only) | — |
| 14 | Initialization | Supported | Memberwise & verified `init`/`init?` (`self.init`, defaults, branching) | Throwing `init`? |
| 15 | Deinitialization | Out of scope | Out of scope (class/noncopyable-only) | — |
| 16 | Optional Chaining | Partial | Chained fields, `.count`, subscripts | Optional-chained verified method / computed-property calls? |
| 17 | Error Handling | Supported | `Result<T, E>`, typed `throws(E)`, untyped `throws` (`any Error`), `mutating throws` | `rethrows` / `try!` stay out of scope |
| 18 | Concurrency | Out of scope | Out of scope (benign attrs tolerated) | — |
| 19 | Macros | Out of scope | Out of scope | Ever verify post-expansion macro output? |
| 20 | Type Casting | Out of scope | Out of scope (`is`/`as?`/`Any`) | — |
| 21 | Nested Types | Supported | Nested `struct`/`enum` in nominals, `class`, and `extension Data` | — |
| 22 | Extensions | Supported | Local value types, `extension Data`, constrained extensions (`where T == Void` / `Equatable` / `Hashable`) | Additional stdlib extensions? |
| 23 | Protocols | Partial | Synthesized `Equatable`/`Hashable`, derived `Comparable` (`<`, `min`/`max`), audited opaque conformances | Custom `Equatable`? Static-dispatch user protocols? |
| 24 | Generics | Partial | Value generics, `Equatable`/`Hashable`, `where` clauses, constrained extensions | `T: Comparable` generic constraint? |
| 25 | Opaque and Boxed Protocol Types | Partial | Audited `//@ extern opaque(...)` types & `any Error` | `some Equatable` parameter sugar? |
| 26 | Automatic Reference Counting | Out of scope | Out of scope (class-only) | — |
| 27 | Memory Safety | Out of scope | Handled via value semantics + `swiftc` | Confirm `~Copyable` stays out of scope |
| 28 | Access Control | Supported | Checked by `swiftc` (`open` excluded) | `private(set)` on stored struct properties? |
| 29 | Advanced Operators | Supported | Pure-arithmetic bitwise/shift (`& \| ^ << >>`), custom `<`/`-`/`+`/`^` | Wrapping ops (`&+`, `&-`, `&*`)? |

---

## Detailed Breakdown by TSPL Chapter

### 1. The Basics
- **Supported**: `let`/`var` (including definite-init uninitialized locals and tuple destructuring `let (a, b) = pair`), compiler-inferred & annotated types, `Int` (`swiftChecked` 64-bit or `mathematical`), checked `UInt8` (`0...255`, decimal/hex/binary literals, `UInt8(_:)` / `Int(_:)` conversions), `Bool`, `String` (`asciiNoCR` or `opaque`), `Optional` (`T?`, `nil`, `if let`, `guard let`, `while let`, `!`, `T!`), `Result<T, E>`, tuples `(A, B, ...)` with `.0`/`.1` projection, integer digit separators, signed `Int.min`, `typealias` (transparent through compiler types).
- **Not supported**: Other fixed-width & unsigned integer types (`Int32`, `UInt16`, `UInt64`, `UInt`, etc.), `Double`/`Float`, named tuple element access (`pair.left`), Swift runtime `assert`/`precondition` statements.
- **Decisions (`?`)**:
  - `?` **Fixed-width / unsigned integers** (`UInt8`, `UInt64`, `Int32`, etc.): needed for byte-level parsers/protocols (e.g., `WordGameScoringKernel` originally used `UInt8`), or keep `Int`-only?
  - `?` **Tuple destructuring & named tuple labels**: low-effort ergonomics win (`let (q, r) = divmod(a, b)`, `res.quotient`) — worth prioritizing?
  - `?` **Floating-point (`Double`/`Float`)**: keep permanently out of scope (SMT IEEE-754 pain), or ever allow as opaque/`//@ extern`?
  - `?` **Runtime `precondition`/`assert`**: translate to proof obligations (like `//@ assert`), ignore, or keep rejected?

### 2. Basic Operators
- **Supported**: `=`, `+`, `-`, `*`, `/`, `%`, unary `-`, compound `+=`, `-=`, `*=`, comparisons (`==`, `!=`, `<`, `<=`, `>`, `>=`), ternary `a ? b : c`, nil-coalescing `??`, ranges `a..<b` and `a...b` (in `for-in` and array slicing `Array(a[lo..<hi])`), logical `!`, `&&`, `||`.
- **Not supported**: `/=`, `%=`, unary `+`, reference identity `===`/`!==` (note: in `//@` specs, `===`/`!==` are LemmaScript compatibility aliases for `==`/`!=`), one-sided ranges (`a[i...]`, `a[..<i]`), lexicographic tuple comparisons (`(1, 2) < (1, 3)`).
- **Decisions (`?`)**:
  - `?` Add `/=`, `%=`, and unary `+` for completeness?
  - `?` Support one-sided range slicing (`Array(a[i...])`, `Array(a[..<i])`) alongside `dropFirst`/`prefix`?
  - `?` Support lexicographic tuple comparisons (`<`, `<=`, `>`, `>=`)?

### 3. Strings and Characters
- **Supported**: `textProfile = "asciiNoCR"` (non-interpolated ASCII literals without `\r`, `==`, `!=`, `.count`, `.isEmpty`, `+`, `.hasPrefix`, `.hasSuffix`, `[String].contains`) and `textProfile = "opaque"` (arbitrary Unicode non-interpolated literals with canonical NFC equality, `==`, `!=`, `.isEmpty`, `Set<String>`, `Dictionary<String, V>`, `[String].contains`, zero caller premise).
- **Not supported**: `Unicode.Scalar`, string interpolation (`"\(x)"`), `+=` on `String`, non-ASCII length/concatenation text profiles (`utf8Bytes`, `unicodeNFC`, `grapheme` — see [DESIGN_SWIFT_STRINGS.md](DESIGN_SWIFT_STRINGS.md)).
- **Decisions (`?`)**:
  - `?` **Unicode text profiles**: Keep `asciiNoCR` as the sole profile long-term (simpler, smaller toolchain, zero bundled Unicode tables), or bring back `utf8Bytes` / `unicodeNFC` / `grapheme` when a consumer requires it?
  - `?` **String interpolation** for `Int`/`Bool`/`String` (`text.swift` already has `describeInt`/`describeBool` Dafny hooks)?
  - `?` **`Character` / `Unicode.Scalar`** (e.g., iterating ASCII characters of a `String`)?

### 4. Collection Types
- **Supported**:
  - `Array<T>`: literals, `.count`, `.isEmpty`, `.first`, `.last`, subscripts, `+`, `append`, `insert(_:at:)`, `remove(at:)`, `Array(a.dropFirst(...))`, `Array(a.prefix(...))`, `Array(a.suffix(...))`, `Array(a[lo..<hi])`, `.contains(x)`, pure inline `map`/`filter`/`allSatisfy`/`contains(where:)`/`first(where:)`/`firstIndex(where:)`.
  - `Set<T>`: literals, `Set()`, `Set(arr)`, `Set(dict.keys)`, `.count`, `.isEmpty`, `.contains`, `.union`, `.intersection`, `.subtracting`, `.insert`, `.remove`.
  - `Dictionary<K, V>`: `[:]`, `[k: v]`, `d[k]`, `d[k] = v`, `d[k] = nil`, `.removeValue(forKey:)`, `.count`, `.isEmpty`, `.keys.contains(k)`.
- **Not supported**: First-class `ArraySlice`, `Array(repeating:count:)`, `removeFirst`/`removeLast`/`popLast`/`swapAt`/`reversed`/`sorted`/`zip`/`enumerated`, `Set` predicates (`isSubset`, `isSuperset`, `isDisjoint`, `symmetricDifference`), `Dictionary` default subscript `d[k, default: v]`, `.values`, `.merge`, `for-in` over `Set`/`Dictionary` (order is unspecified in Swift).
- **Decisions (`?`)**:
  - `?` Which next `Array` methods matter most: `Array(repeating:count:)`, `swapAt`, `popLast`/`removeLast`, `reversed`, `sorted`, `enumerated`?
  - `?` Add `Set` predicates (`isSubset`, `isSuperset`, `isDisjoint`, `symmetricDifference`) — straightforward in Dafny?
  - `?` Add `Dictionary` `d[k, default: v]`?
  - `?` Keep `for x in set` / `for (k, v) in dict` permanently rejected due to nondeterministic iteration order?

### 5. Control Flow
- **Supported**: `if` / `else if` / `else`, `guard`, `if` and `switch` expressions, exhaustive `switch` on enums and optionals (grouped cases `case .a, .b:`, `let`/`var` payload bindings, `_`, `default`), `while`, `while let`/`while var`, `for i in lo..<hi`, `for i in lo...hi`, `for x in xs`, unlabelled `break`/`continue`, `return` and implicit single-expression return.
- **Not supported**: `repeat-while`, `for-in` with `where`, `switch` on `Int`/`String`/ranges/tuples, `switch` `where` clauses, nested patterns, `if case` / `guard case` / `while case`, `@unknown default`, `fallthrough`, labelled `break`/`continue`, `defer`, `#available`, `#if` conditional compilation.
- **Decisions (`?`)**:
  - `?` **`switch` on `Int`, `String`, and ranges** (plus `where` guards and nested patterns): very common in real Swift domain code — Tier 1 priority?
  - `?` **`if case` / `guard case`** pattern matching on enums?
  - `?` **`repeat-while`** and **`for x in xs where ...`**?
  - `?` **`defer`** (deterministic lexical exit in value code, or unnecessary complexity)?
  - `?` **Labelled `break`/`continue`** for nested loops?

### 6. Functions
- **Supported**: Free functions, argument labels and `_`, `Void` return, implicit single-expression return, overloading (resolved via SourceKit USRs), recursion (`//@ decreases` and structural descent).
- **Not supported**: `inout` parameters, default parameter values, variadic parameters (`T...`), nested functions, first-class function values `(A) -> B`.
- **Decisions (`?`)**:
  - `?` **`inout` parameters**: mechanically very close to `mutating func` (copy-in/copy-out via Dafny `returns`, with `swiftc` enforcing exclusivity) — worth adding?
  - `?` **Default parameter values**: common in ergonomic Swift APIs (`func clamp(_ x: Int, min: Int = 0)`) — worth supporting?
  - `?` **Local nested helper functions** (non-capturing or immutable-capturing)?

### 7. Closures
- **Supported**: Single-expression pure inline closures (named param or `$0`) passed to `Array` `map`, `filter`, `allSatisfy`, `contains(where:)`, `first(where:)`, `firstIndex(where:)`.
- **Not supported**: General/escaping closures, mutating captures, capture lists, multi-statement closures, potentially trapping closure bodies (division, indexing, force-unwrap), `@autoclosure`, higher-order parameters on user-defined functions.
- **Decisions (`?`)**:
  - `?` Expand the curated stdlib list (`flatMap`, `sorted(by:)`) beyond the pure inline closures in [DESIGN_SWIFT_HASHABLE.md](DESIGN_SWIFT_HASHABLE.md#4-pure-inline-collection-closures-and-for-in-index)?
  - `?` Support potentially trapping predicates (requires reached-prefix safety obligations for short-circuit queries)?
  - `?` Keep general first-class/escaping closures permanently out of scope?

### 8. Enumerations
- **Supported**: Fieldless enums, associated-value enums, `indirect enum` / `indirect case`, generic enums, `Int`/`String` raw-value enums, synthesized `Equatable`/`Hashable`, enum methods and verified computed properties.
- **Not supported**: `.rawValue` property and `init?(rawValue:)` lookup, `CaseIterable` (`.allCases`), empty enums, defaulted associated values, non-`Int`/`String` raw value types.
- **Decisions (`?`)**:
  - `?` Wire up **`.rawValue`** and **`init?(rawValue:)`** for `Int`/`String` raw-value enums (since raw-value enum declarations are already accepted)?
  - `?` Support synthesized **`CaseIterable`** (`.allCases` as a sequence of constructors)?

### 9. Structures and Classes
- **Supported**: Local stored `struct`s (non-generic, generic, recursive through arrays/enums), value semantics, synthesized `Equatable`/`Hashable`, field and nested path updates (`s.field = v`, `arr[i].field = v`).
- **Not supported**: `class`, reference semantics, object identity (`===`/`!==`), reference-typed stored fields.
- **Decisions (`?`)**:
  - `?` Confirm **`class` is permanently out of scope** (aligning with the Value-Semantics Core positioning in [SUBSET.md](SUBSET.md)).

### 10. Properties
- **Supported**: Stored `let`/`var` properties on structs, verified read-only computed properties (`//@ verify var prop: T { ... }`).
- **Not supported**: Unverified computed properties, computed property setters (`set`), `static let` / `static var` properties, `lazy` properties, property observers (`willSet`/`didSet`), property wrappers, stored property default values, key paths (`\Type.prop`).
- **Decisions (`?`)**:
  - `?` **`static let` constants** (e.g., `static let maxAttempts = 6` on a struct/enum or top-level `let` constants) — very common in domain modules, easy to lower to Dafny `const`?
  - `?` **Stored property default values** (`var count: Int = 0`)?
  - `?` **Computed property `set`** (desugars like a `mutating func`)?
  - `?` Keep property wrappers, observers, and `lazy` permanently out of scope?

### 11. Methods
- **Supported**: `struct`/`enum` instance methods, `static` methods, `mutating` methods (including `Void`-returning mutating methods and `self.field = v`), implicit `self` reads.
- **Not supported**: `class` methods, `callAsFunction`.
- **Decisions (`?`)**:
  - `?` Full **`self = ...` reassignment** inside `mutating` methods (particularly idiomatic on enums like `mutating func next() { self = .done }`) — verify/support if not already covered?
  - `?` `callAsFunction` (likely out of scope)?

### 12. Subscripts
- **Supported**: Built-in `Array` and `Dictionary` subscripts.
- **Not supported**: User-defined `subscript(...)` on structs/enums.
- **Decisions (`?`)**:
  - `?` Support verified read-only (`get`) user-defined `subscript` (lowering like a `//@ verify` method), or defer?

### 13. Inheritance
- **Out of scope**: Class-only in Swift (`subclass`, `override`, `super`, `final`).

### 14. Initialization
- **Supported**: Synthesized memberwise struct initializers and local direct-assignment initializers (`self.field = param` assigning each stored field once), contextual `.init(...)`.
- **Not supported**: General custom initializers with validation/computation, failable initializers (`init?`), throwing initializers, initializer delegation (`self.init(...)`), default values in init, class initializers.
- **Decisions (`?`)**:
  - `?` **Verified custom `init(...)` and failable `init?(...)`** on structs/enums (`//@ verify init(...)`) — unlocks enforcing struct invariants at construction time?
  - `?` **Defaulted parameters / stored property defaults** in memberwise `init`?

### 15. Deinitialization
- **Out of scope**: `deinit` only applies to classes and `~Copyable` types.

### 16. Optional Chaining
- **Supported**: Chained stored field reads (`a?.b`), array `.count` (`a?.count`), and array subscripts (`a?[i]`), preserving single receiver evaluation and optional nesting depth.
- **Not supported**: Optional-chained method calls (`a?.foo()`), optional-chained verified computed properties, optional-chained mutation (`a?.x = v`).
- **Decisions (`?`)**:
  - `?` Support optional-chained calls to verified methods and computed properties (`a?.isUrgent`, `a?.score()`)?

### 17. Error Handling
- **Supported**: `Result<T, E>` (`.success`, `.failure`, `==`/`!=`, `get()`, exhaustive `switch`), Swift 6 typed `throws(E)`, and untyped `throws` (`any Error`, via zero-axiom `SwiftAnyError`) on free functions, non-mutating methods, and `mutating` methods (`throw`, `try`, typed→untyped widening, `try?`, catch-all `do`/`catch`, typed enum-case `catch` with automatic rethrow, and audited `//@ extern` `Error` initializers). `\result` in `//@ ensures` has type `Result<T, E>` or `Result<T, any Swift.Error>`.
- **Not supported**: `rethrows`, `try!`, throwing initializers, downcast/pattern catches on untyped `do`, `catch ... where ...` clauses.

### 18. Concurrency
- **Out of scope**: `async`/`await`, `Task`, `TaskGroup`, `actor`, `AsyncSequence`, actor isolation.
- **Note**: Benign concurrency annotations (`@Sendable`, `@MainActor`) are already permitted syntactically on verified declarations so verified pure cores compile cleanly inside Swift 6 strict-concurrency apps.

### 19. Macros
- **Out of scope**: Authoring macros; `MacroExpansionExprSyntax` and `MacroExpansionDeclSyntax` are currently rejected.
- **Decisions (`?`)**:
  - `?` Keep macros permanently rejected inside verified functions, or ever allow verifying compiler-expanded macro output?

### 20. Type Casting
- **Out of scope**: Dynamic runtime casting (`is`, `as?`, `as!`, `Any`, `AnyObject`).

### 21. Nested Types
- **Supported**: Nested `struct` and `enum` declarations inside modeled nominal types.
- **Not supported**: Types nested inside function bodies or classes.

### 22. Extensions
- **Supported**: Extensions on local `struct`/`enum` adding `//@ verify` methods, `mutating` methods, `static` methods, verified computed properties, and synthesized `Equatable`/`Hashable` conformances.
- **Not supported**: Conditional extensions (`extension Box where T: Equatable`), extensions on standard-library/external types (`extension Array`, `extension Int`).
- **Decisions (`?`)**:
  - `?` Support verified methods/computed properties in **extensions on stdlib types** (e.g., `extension Array` helpers)?
  - `?` Support **conditional extensions** (`extension Box where T: Equatable`)?

### 23. Protocols
- **Supported**: Compiler-synthesized `Equatable` and `Hashable` conformances on local value types, plus `T: Equatable` / `T: Hashable` generic constraints.
- **Not supported**: User-defined protocols, protocol default implementations, custom `static func ==` / `hash(into:)`, `Comparable`, `Codable`, `CaseIterable`, protocol compositions, existential `any Protocol`.
- **Decisions (`?`)**:
  - `?` **`Comparable`** (`<`, `<=`, `>`, `>=` on constrained generics `T: Comparable` — needed for verified sorting/binary search/trees)?
  - `?` **Custom `Equatable`** (requiring proof of reflexivity/symmetry/transitivity, or keep synthesized-only)?
  - `?` **Static-dispatch user protocols** (explicit dictionary/witness passing per [DESIGN_SWIFT_GENERICS.md](DESIGN_SWIFT_GENERICS.md) and [DESIGN_PROTOCOLS.md](DESIGN_PROTOCOLS.md)), or stay focused on concrete types + stdlib value protocols?

### 24. Generics
- **Supported**: Generic free functions, generic `struct`s and `enum`s, unconstrained `T`, `T: Equatable`, `T: Hashable` (lowered to Dafny `T(==)`).
- **Not supported**: `where` clauses, constraints beyond `Equatable`/`Hashable`, associated types, generic subscripts, parameter packs (`each T`), conditional conformances.
- **Decisions (`?`)**:
  - `?` Allow **`where` clauses** when they only express already-supported constraints (`where T: Equatable`)?
  - `?` Add **`T: Comparable`** constraint?
  - `?` Keep parameter packs (`each T`) permanently out of scope?

### 25. Opaque and Boxed Protocol Types
- **Out of scope**: Opaque return types (`some P`) and boxed existentials (`any P`).
- **Decisions (`?`)**:
  - `?` Ever desugar Swift 5.7 **`some Equatable` parameter syntax** (`func f(_ x: some Equatable)`) to `<T: Equatable>`?

### 26. Automatic Reference Counting
- **Out of scope**: Class-only (`weak`, `unowned`, reference cycles).

### 27. Memory Safety
- **Handled implicitly**: `swiftc` enforces Swift's exclusivity rules; LemmaSwift lowers value mutations as pure functional updates without heap aliasing.
- **Out of scope**: Noncopyable types (`~Copyable`), explicit `borrowing`/`consuming` parameter semantics (ownership modifiers on stdlib signatures are stripped internally).
- **Decisions (`?`)**:
  - `?` Confirm `~Copyable` / ownership modifiers stay out of scope?

### 28. Access Control
- **Supported**: `private`, `fileprivate`, `internal`, `public`, `package` are accepted on verified declarations and checked by `swiftc`.
- **Not supported**: `open` (class-only), parameterized setter visibility (`private(set)` / `internal(set)`).
- **Decisions (`?`)**:
  - `?` Allow **`private(set)`** (and `internal(set)` / `fileprivate(set)`) on stored `struct` properties? (Very common in Swift value models that expose read-only state modified via `mutating` methods.)

### 29. Advanced Operators
- **Supported**: Pure-arithmetic checked bitwise and shift operators (`&`, `|`, `^`, `<<`, `>>`, and compound assignments) on `Int` and fixed-width integers (with Swift shift-width bounds checks), plus verified custom `<`, `-`, `+`, and throwing `^` binary operators.
- **Not supported**: Bitwise `~`, wrapping overflow operators (`&+`, `&-`, `&*`), custom `==`/`!=`.

---

## Consolidated `?` Decision Queue

High-leverage decisions to settle first:
1. **Error handling (Ch. 17)**: `Result<T, E>` and/or typed `throws(E)`?
2. **Pattern matching & `switch` (Ch. 5, 8)**: `switch` on `Int`/`String`/ranges + `where` clauses, `if case`/`guard case`, and enum `.rawValue` / `init?(rawValue:)`?
3. **Value-type ergonomics (Ch. 1, 6, 10, 14, 28)**: `static let` constants, `inout` parameters, `private(set)` properties, tuple destructuring/labels, verified custom `init` / `init?`?
4. **Numeric & text boundaries (Ch. 1, 3, 29)**: Fixed-width ints (`UInt8`, etc.)? Bitwise/wrapping ops? Stick to `asciiNoCR` or restore Unicode text profiles?
5. **Generics & protocols (Ch. 23, 24)**: Add `Comparable` and `where` clauses? Static-dispatch user protocols or stdlib value protocols only?
6. **Closures & collections (Ch. 4, 7)**: Next stdlib combinators (`reduce`, `compactMap`, `sorted(by:)`) and `Array`/`Set`/`Dictionary` helpers?
