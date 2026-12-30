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
| 5 | Control Flow | Partial | Structured control flow, exhaustive `switch` (enums/Optionals/Results/tuples/structs/opaque/literals/ranges), `if`/`guard case`, `fallthrough`, `for ... where`, `for \index` | `switch` `where`? `repeat`? `defer`? |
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
| 22 | Extensions | Supported | Local value types, `extension Data`/`UUID`/`String`/`<Opaque>`, constrained extensions (`where T == ConcreteType` / `Equatable` / `Hashable`) | Additional stdlib extensions (`Int`, `Array`, `Set`, `Dictionary`)? |
| 23 | Protocols | Partial | Synthesized `Equatable`/`Hashable`, derived `Comparable` (`<`, `min`/`max`), audited opaque conformances | Custom `Equatable`? Static-dispatch user protocols? |
| 24 | Generics | Partial | Value generics, `Equatable`/`Hashable`, `where` clauses, constrained extensions | `T: Comparable` generic constraint? |
| 25 | Opaque and Boxed Protocol Types | Partial | Audited `//@ extern opaque(...)` types & `any Error` | `some Equatable` parameter sugar? |
| 26 | Automatic Reference Counting | Out of scope | Out of scope (class-only) | — |
| 27 | Memory Safety | Out of scope | Handled via value semantics + `swiftc` | Confirm `~Copyable` stays out of scope |
| 28 | Access Control | Supported | Checked by `swiftc` (`private(set)` stored properties allowed; `open` excluded) | — |
| 29 | Advanced Operators | Supported | Pure-arithmetic bitwise/shift (`& \| ^ ~ << >>`), custom `<`/`-`/`+`/`^` | Wrapping ops (`&+`, `&-`, `&*`)? |

---

## Authoritative Acceptance Details & Open Scope Questions

For the complete, up-to-date list of accepted types, expressions, statements, contracts, and limits in `tools/`, see [SUBSET.md](SUBSET.md).

Genuinely open scope questions (staged for design review under [`Docs/proposals/`](proposals/) where a proposal exists):

1. **Value-type `inout` & wrapping arithmetic (Ch. 6, 29):** Value-type `inout` parameters, wrapping overflow operators (`&+`, `&-`, `&*`), and `Range.map` / `flatMap` — see [DESIGN_INOUT_AND_WRAPPING_ARITHMETIC.md](proposals/DESIGN_INOUT_AND_WRAPPING_ARITHMETIC.md). (`T(truncatingIfNeeded:)` is already supported.)
2. **Stdlib & protocol extensions (Ch. 22):** Extending `Int`, `Array`, `Set`, `Dictionary`, `Optional`, and stdlib protocols beyond `Foundation.Data`, `Foundation.UUID`, `Swift.String`, and opaque types — see [DESIGN_STDLIB_EXTENSIONS.md](proposals/DESIGN_STDLIB_EXTENSIONS.md).
3. **Protocols & generics (Ch. 23, 24, 25):** Custom `Equatable` / `Hashable` ([DESIGN_CUSTOM_EQUATABLE.md](proposals/DESIGN_CUSTOM_EQUATABLE.md)), static-dispatch value protocols and `T: Comparable` generics ([DESIGN_PROTOCOLS.md](proposals/DESIGN_PROTOCOLS.md)), and `some Equatable` parameter sugar.
4. **Type invariants & verified boundaries (Ch. 9, 14):** Struct-level `//@ invariant` and verified `Codable` deserialization ([DESIGN_TYPE_INVARIANTS.md](proposals/DESIGN_TYPE_INVARIANTS.md)), throwing initializers, CoW structs ([DESIGN_COW_STORAGE.md](proposals/DESIGN_COW_STORAGE.md)), and bounded mutable `final class` ([DESIGN_MUTABLE_FINAL_CLASS.md](proposals/DESIGN_MUTABLE_FINAL_CLASS.md)).
5. **Strings, bytes & spans (Ch. 3, 27):** Additional Unicode text profiles (`utf8Bytes`, `unicodeNFC`, `grapheme` — see [DESIGN_SWIFT_STRINGS.md](DESIGN_SWIFT_STRINGS.md)), string interpolation, and `borrowing Span<UInt8>` ([DESIGN_SPAN_AND_BYTE_BUFFERS.md](proposals/DESIGN_SPAN_AND_BYTE_BUFFERS.md)).
6. **Remaining language ergonomics (Ch. 1, 2, 5, 7, 10, 12, 16):** Floating-point (`Double`/`Float`), unary `+`, lexicographic tuple `<`/`>`, `switch` `where` clauses, `repeat-while`, `defer`, `sorted(by:)`, computed `set`, read-only user `subscript`, and optional-chained verified method / computed-property calls (currently unsupported).
