# LemmaSwift Verified Subset Cheat Sheet

Authoritative full matrix: https://docs.lemmaswift.org/subset/

## Supported Core Constructs

| Category | Supported |
| --- | --- |
| **Declarations** | Free `func`, `struct`/`enum` instance, `static`, and `mutating` methods, `init`/`init?`/`init!` (with stored defaults & `self.init`), `//@ verify` computed properties (`get`, `get throws`), stateless `class` `static func` (and `final`/`private` stateless instance methods), `extension Foundation.Data` / `UUID` / `String`. |
| **Integers** | `Int` (64-bit checked under `swiftChecked`, unbounded under `mathematical`); fixed-width `UInt8`, `UInt16`, `UInt32`, `UInt64`, `Int32`, `Int64`, `UInt` with `.min`/`.max`, bitwise/shifts (`& \| ^ ~ << >>`), checked conversions, `bitPattern:`, `truncatingIfNeeded:`, `addingReportingOverflow`/`subtractingReportingOverflow`, `T.random(in:)`. |
| **Foundation & primitives** | `Bool`, `Foundation.Data` (preserves slice `startIndex`), `Foundation.UUID` (zero-axiom, `Equatable`/`Hashable`), `Range<T>`, `ClosedRange<T>`, tuples (positional & labeled), `Optional<T>`, `Result<T, E>`. |
| **Strings** | **`textProfile = "opaque"`** (recommended default): any Unicode literal, `==`, `!=`, `.isEmpty`, `Set`/`Dictionary`/array membership, zero caller premise.<br>**`textProfile = "asciiNoCR"`**: adds `.count`, `+`, `<`/`<=`/`>`/`>=`, `.hasPrefix`, `.hasSuffix`, `.uppercased()`, `Character`, function-local `String.Index`, `Substring`, and `T(_:radix:)` (`2...36`), requiring ASCII without `\r`. |
| **Collections** | `[T]` (literals, indexing, `+`, `append`, `insert`, `remove`, `dropFirst`/`prefix`/`suffix`, `Array(slice)`, `.contains`), `Set<T>` (set algebra, `formUnion`, `insert`, `remove`), `Dictionary<K, V>` (subscripts, `d[k] = nil`, `removeValue`, `keys.contains`, `merging(_:uniquingKeysWith:)`). |
| **Collection closures** | Pure single-expression inline `map`, `compactMap`, `filter`, `allSatisfy`, `contains(where:)`, `first(where:)`, `firstIndex(where:)`, `zip(a, b).map`, plus multi-statement checked `reduce(_:_:)`. No division, indexing, `!`, mutation, or non-`pure` calls inside pure closures. |
| **Value types & generics** | Local stored `struct`s, `enum`s (fieldless, associated-value, `indirect` recursive, `Int`/`UInt*`/`Int*`/`String` raw-value with `.rawValue` / `init?(rawValue:)`), synthesized `Equatable`/`Hashable`, custom `<`/`-`/`+` + `Comparable`/`min`/`max`, unconstrained and `Equatable`/`Hashable`-constrained generics (`where` clauses & constrained extensions). |
| **Error handling & flow** | Swift 6 typed `throws(E)` and untyped `throws` (`any Error`), `throw`, `try`, `try?`, `do`/`catch`, `if`/`if let`/`if case`/`guard`/`switch` (tuples, enums, optionals, literals, unconditional `fallthrough`, tail `break`), `while`, `for i in lo..<hi`, `for x in xs` (with `\index`), `assert`/`precondition`/`fatalError`, non-capturing local `func` helpers. |

## Common Refusals & Clean Workarounds

| Rejected in verified code | Recommended workaround |
| --- | --- |
| `Double` / `Float` | Represent quantities as exact `Int` (cents, basis points, milliseconds, or `struct Rational`) in `Core`; format decimals in the unverified UI layer. |
| Mutable `class` / `actor` / `async` | Model state + pure transitions in a `struct` inside `Core`; wrap it in `@Observable` / `@MainActor` / `actor` in `App`. |
| `String.count`, `+`, prefix/suffix under `opaque` | Keep Unicode-bearing models in an `opaque` module and put pure ASCII parsers/formatters in a second `[[modules]]` entry in `lemmaswift.toml` with `textProfile = "asciiNoCR"` and disjoint `sources`. |
| String interpolation `"\(x)"` | Keep formatting/logging strings in unverified code (or `compilationSources`). |
| Direct `ArraySlice` indexing (`slice[i]`) | Materialize `Array(slice)` or pass `(array, startIndex, endIndex)` indices explicitly. |
| Custom `static func ==` | Normalize/canonicalize values inside a validated `init` / `init?` so Swift's synthesized structural `Equatable` matches logical equality. |
| Unverified computed property read | Add `//@ verify` (and `//@ pure` if used in contracts) to the computed property getter. |
| `try!`, `rethrows`, `inout`, `defer`, `repeat`, `Int8`/`Int16` raw-value enums | Use `try` / `try?` / `throws(E)`, `mutating func` instead of `inout`, `while` instead of `repeat`, and `Int`/`UInt8` raw values. |
| Generic `Sendable` constraint (`<T: Equatable & Sendable>`) | Constrain `<T: Equatable>` on the type and add `extension MyType: Sendable where T: Sendable {}`. |
