# Verified Swift Subset

This reference lists the Swift declarations, types, expressions, statements, and workspace contracts accepted by LemmaSwift, together with their Dafny proof models and refusal boundaries.

`lemmaswift gen` emits Dafny code for supported Swift declarations; `lemmaswift check` also runs Dafny verification and staged `dafny audit` reconciliation under the active verification model.

See [../tools/README.md](../tools/README.md) for CLI commands, [SEMANTICS.md](SEMANTICS.md) for the formal proof claim and lowering rules, [ANNOTATIONS.md](ANNOTATIONS.md) for the `//@` specification language, [DESIGN.md](DESIGN.md) for subsystem design rationales, and [ARCHITECTURE.md](ARCHITECTURE.md#codebase-map) for implementation entry points.

## Declarations and calls

- **`//@ verify`** selects a declaration for translation and proof:
  - free functions (including `Void`-returning functions);
  - `struct` and `enum` instance methods, `static` methods, `mutating` methods, and `init` / `init?` / `init!` initializers (including stored-property default values, branching/guard initialization, and `self.init` delegation);
  - verified members on `extension Foundation.Data`, `extension Foundation.UUID`, `extension Swift.String`, and `extension <OpaqueType>` (plus `Foundation.Data` `init` / `init?` delegating via `self.init(...)`);
  - stateless `static func` methods on `class` types (no instance or heap access), stateless (`self`-free) `private` instance methods on non-generic classes, and stateless (`self`-free) instance methods on fieldless non-generic classes when the class or method is `final` — or when explicitly marked `//@ assume_final` (which emits an auditable `lemma {:axiom} <name>_assume_final()` surfaced by `dafny audit`);
  - computed properties (`var name: T { ... }`, including `get throws` / `get throws(E)` and properties with an unverified `set`).
- **`//@ extern`** on a non-mutating function, `static func`, computed property, stored `static let` / `static var`, or non-failable `Error` `init(...)` skips body translation and emits a trusted `function {:axiom}` or `method {:axiom}` with its contracts (surfaced by `dafny audit`). It is mutually exclusive with `//@ verify`. Supports `#fileID` / `#function` / `#line` defaults, `@autoclosure` diagnostic parameters (checked by a compiler-backed allowlist that rejects trapping or mutating ignored arguments), `Void` calls, and `Never` returns (`ensures false`).
- **`//@ extern opaque`**, **`//@ extern opaque(equatable)`**, and **`//@ extern opaque(hashable)`** on a non-generic `struct` / `enum` / `class` or empty `extension T {}` declare an audited uninterpreted Dafny value type (`type {:axiom} T(!new)` or `type {:axiom} T(==, !new)`, surfaced by `dafny audit`) with `swiftc`-probed protocol conformances and zero field, initializer, or `mutating` leakage. See [DESIGN.md](DESIGN.md#external-boundaries-opaque-types-and-stub-modules).
- **Generics and constrained extensions:** Selected declarations and nominal types support unconstrained type parameters (`T`), `Equatable` / `Hashable` constraints (`T: Equatable`, `T: Hashable`, and `where` clauses lowered to Dafny `T(==)`), and constrained extensions (`extension Box where T == ConcreteType` for any modeled concrete type including `Void`, or `where T: Equatable` / `T: Hashable`). See [DESIGN.md](DESIGN.md#generics-and-extensions).
- **Error handling (`throws(E)` and `throws`):** Selected functions, methods (`mutating` and non-mutating), `//@ pure` functions, and computed properties support Swift 6 typed throws (`throws(MyError)` for any modeled `Error` value type) and untyped `throws` (`any Swift.Error`, modeled via zero-axiom `SwiftAnyError`). Receiver updates on `mutating throws` methods are preserved on both normal return and `throw`. In `//@ ensures`, `\result` has type `Result<ReturnType, MyError>` or `Result<ReturnType, any Swift.Error>`. See [DESIGN.md](DESIGN.md#error-handling).
- **Call resolution and defaults:** Calls to verified functions, methods, initializers, and computed properties resolve by compiler USR across all files in a configured module (including overload selection, shadowing, and `#if` active branches). Default parameter values on verified declarations are proved universally over all inputs, and verified call sites may omit defaulted arguments. Non-capturing, non-recursive local `func` helpers inside verified bodies lower inline.
- **Specification calls:** Expressions inside `//@` contracts may call selected `//@ pure` functions, methods, and computed properties (with labeled or unlabeled arguments), struct/enum constructors, and pure inline collection combinators.

**Rejected declarations and signatures:** `async`, `rethrows`, generic constraints beyond `Equatable` / `Hashable` and concrete same-type `where` clauses, parameter packs, `inout` parameters, variadic parameters, throwing initializers, protocols with verified default implementations, actors, stateful (`self`-referencing) class instance methods, non-`final` / non-`private` class instance methods without `//@ assume_final`, and capturing or recursive nested local functions.

## Types

See [SEMANTICS.md](SEMANTICS.md#representation-invariants) for internal Dafny carrier definitions and representation validity predicates.

| Swift Type | Scope and Limits |
| --- | --- |
| `Bool` | Full Boolean value semantics. |
| `Int` | 64-bit signed integer under `swiftChecked` (unbounded under `mathematical`); refinable to `nat` or `int` via `//@ type`. |
| Fixed-width integers (`UInt8`, `UInt16`, `UInt32`, `UInt64`, `Int32`, `Int64`, `UInt`) | Exact bit-width bounds, `.min` / `.max`, checked arithmetic, bitwise/shift ops (`&`, `\|`, `^`, `~`, `<<`, `>>`), conversions (`T(_:)`, `T(exactly:)`, `T(bitPattern:)`, `T(truncatingIfNeeded:)`, `UInt8(ascii:)`), `isMultiple(of:)`, `.bigEndian` (`UInt16`/`32`/`64`), `addingReportingOverflow` / `subtractingReportingOverflow`, `advanced(by:)`, and `T.random(in:)`. |
| `Foundation.Data` | Byte buffer value preserving non-zero Foundation slice indices (`Data.==` compares byte contents only; `Data` keys normalize `startIndex` to `0`). See `Foundation.Data` operations below. |
| `Foundation.UUID` | Value passing, struct/enum fields, `==` / `!=`, `Set<UUID>`, and `Dictionary<UUID, V>` (zero axioms). |
| Opaque types (`//@ extern opaque(...)`) | Audited uninterpreted value types (`opaque`, `opaque(equatable)`, `opaque(hashable)`) with `swiftc`-probed conformances and zero structural leakage. |
| `Range<T>` / `ClosedRange<T>` | Half-open (`..<`) and closed (`...`) ranges over integer-like `T` with checked construction (`lo <= hi`), `.lowerBound`, `.upperBound`, `.isEmpty`, `.startIndex` / `.endIndex` (`Range`), and `.contains(_:)`. |
| `String`, `Substring` & `Character` | Modeled under `textProfile = "asciiNoCR"` (ASCII without `\r`, plus `Character` and function-local `String.Index`) or `textProfile = "opaque"` (arbitrary Unicode with canonical NFC equality). |
| Type parameter `T` | Unconstrained `T` or equality-capable `T: Equatable` / `T: Hashable`. |
| `[T]` / `Array<T>` & `ArraySlice<T>` | Value arrays bounded by `Int64.max` in `swiftChecked`. Slicing (`a[i...]`, `a[..<i]`, `a[lo..<hi]`, `a[lo...hi]`, `a[...]`, `dropFirst`, `prefix`, `suffix`) yields `ArraySlice<T>` usable via `Array(slice)`, `Data(slice)`, `.count`, `.isEmpty`, `.first`, `.last`, `+`, `append(contentsOf:)`, and pure closures; direct `slice[i]` subscripting is rejected. |
| `Set<T>` | Finite value sets (`Int64.max`-bounded in `swiftChecked`) over any modeled `Hashable` element type. |
| `Dictionary<K, V>` | Finite value maps (`Int64.max`-bounded in `swiftChecked`) over any modeled `Hashable` key and modeled value type. |
| Tuples `(A, B, ...)` | Positional (`.0`, `.1`, …) and labeled (`.label`) projection and destructuring. |
| `T?` / `Optional<T>` | Optional values for any modeled type, preserving nested optionals (`nil` vs `.some(nil)`). |
| `Result<T, E>` | Typed success/failure values for any modeled `T` and `E`. |
| `any Error` / `Error` | Untyped error existential (non-`Equatable`, non-`Hashable`); supports untyped `throws`, `Result<T, any Error>`, catch-all `do`/`catch`, typed-to-untyped widening, and `//@ extern` error initializers. |
| Local stored `struct` | Non-generic or generic value structs with compiler-resolved stored fields and `static let` constant inlining. |
| Local `enum` | Non-generic or generic enums: fieldless, associated-value, recursive `indirect`, and raw-value (`Int`, `Int32`, `Int64`, `UInt`, `UInt8`, `UInt16`, `UInt32`, `UInt64`, `String`; `Int8` and `Int16` are rejected). |

**Unsupported types:** Floating-point types (`Float`, `Double`), `Int8` / `Int16`, first-class function/closure values, mutable class instances, existentials other than `any Error`, and actors. See [DESIGN.md](DESIGN.md) for the design decisions behind these models.

### Stored structs and value methods

Structs referenced by verified declarations may hold stored properties of any modeled value type (including generic parameters, `private(set)` / `internal(set)` visibility, and default values). Nested nominal declarations (including value types nested inside `class`, `extension SomeClass`, or `extension Foundation.Data`) and type-only Swift files in a configured module are supported, along with compiler-resolved non-generic and specialized-generic `typealias`es.

Supported operations:

- Pass, return, copy, replace, and structurally compare (`==` / `!=` with SILGen-verified synthesized `Equatable`) struct values.
- Read stored properties, inlined `static let` constants, and `//@ verify` computed properties.
- Construct values via the synthesized memberwise initializer or a verified `init` / `init?` / `init!` initializer (supporting prelude bindings, assertions, `guard` / branching field initialization, and `self.init` delegation, with arguments evaluated left-to-right).
- Update local struct fields and nested value paths (`next.field = v`, `arr[i].field = v`, `self.field = v` inside `mutating func`), lowered as pure functional updates.
- Call `//@ verify` or `//@ extern` instance methods, `static` methods, and `mutating` methods.

**Rejected on modeled structs:** Unverified computed properties referenced from verified code, property wrappers, `willSet` / `didSet` observers, `lazy` properties, custom `static func ==` or `hash(into:)`, custom `subscript` declarations, extensions constrained on unmodeled protocols, and reference-typed stored fields. Empty conditional conformance extensions (such as `extension Box: Codable where T: Codable {}`), synthesized/marker conformances (`Equatable`, `Hashable`, `Codable`, `Sendable`, `Identifiable`), and standard attributes (`@frozen`, `@usableFromInline`, `@inlinable`, `@discardableResult`, `@Sendable`, `@available`, `@MainActor`, `nonisolated`) are permitted.

### Enums and pattern matching

Supported enums include fieldless enums, associated-value enums, `indirect` recursive enums, generic enums, and raw-value enums over `Int`, modeled fixed-width integers, and `String`.

- Construct cases via `Type.case(...)`, contextual `.case(...)`, nullary `.case`, or verified `init` / `init?` / `init!` (`self = .case(...)`).
- Access `.rawValue` and `E(rawValue:)` on supported raw-value enums (lowered constructively with zero axioms).
- Compare enum values with SILGen-verified synthesized `Equatable` (`==` / `!=`).
- Match with `if case`, `guard case`, and exhaustive `switch` statements and `switch` expressions (in both Swift bodies and `//@` specifications), supporting:
  - enum, `Optional`, and `Result` cases, payload bindings (`let` / `var`), grouped cases (`case .a, .b:`, including multi-case arms with matching payload bindings), and single-level nested patterns on single-payload cases (`case .outer(.inner(let v)):`),
  - tuple switches (`switch (a, b)`),
  - scalar literal and integer range patterns (`..<`, `...`, `..<hi`, `...hi`, `lo...`, `static let`, `UInt8(ascii:)`, verified pure static properties) over integers, `Bool`, `Character`, `String`, `Equatable` structs, and `opaque(equatable)` types,
  - `case let x:` catch-alls, `_` wildcards, `default`, unconditional `fallthrough` into non-binding cases, and unlabeled tail `break` (`default: break`).
- Recursive value types (`indirect enum` and array-recursive structs) lower to inductive Dafny datatypes with zero axioms; Dafny checks structural termination and datatype inhabitance.

**Rejected on enums and `switch`:** Custom `static func ==`, empty enums, enum cases with default payload expressions, `switch` `where` guards, multi-level nested non-tuple patterns, `@unknown default` in verified bodies, conditional `fallthrough` (or `fallthrough` into a binding case), and labeled or non-tail `break` inside `switch`.

## Expressions and statements

| Feature | Supported Forms and Boundaries |
| --- | --- |
| Literals & bindings | Decimal, hex (`0x...`), and binary (`0b...`) integer literals with `_` separators (including signed `Int.min`), `Bool` literals, non-interpolated string/character literals, parameter/local references, and C time constants (`NSEC_PER_USEC`, `NSEC_PER_MSEC`, `NSEC_PER_SEC`, `USEC_PER_SEC`). |
| Arithmetic & bitwise | `+`, `-`, `*`, `/`, `%`, unary `-`, bitwise `&`, `\|`, `^`, `~`, `<<`, `>>`, integer comparisons (including mixed-width comparisons), and `min`/`max` (on integers and verified `Comparable` types). |
| Custom operators & `Comparable` | Verified `static func <`, `-`, `+`, `^` on value types, plus SILGen-verified derived `Comparable` `<=`, `>`, `>=` lowered with single left-to-right evaluation. Custom `==` / `!=` remain rejected. |
| Boolean & branching expressions | `&&`, `||`, `!`, ternary `cond ? a : b`, `if` / `if let` expressions, and exhaustive `switch` expressions with short-circuit evaluation preserved. |
| `==` / `!=` | `Int`, fixed-width integers, `Bool`, `Character`, `String`, same-origin `String.Index` (`asciiNoCR`), `Range`/`ClosedRange`, `Foundation.Data`, `Foundation.UUID`, `opaque(equatable)` / `opaque(hashable)` types, `Equatable` generics, synthesized-`Equatable` structs/enums, tuples, `Array`, `Set`, `Dictionary`, `Optional`, and `Result`. |
| Calls | Compiler-bound free functions, instance/`static`/`mutating` methods, initializers, and verified computed properties (including contextual `.staticMember` shorthand and omitted defaulted arguments). |
| `Array` operations | **Init:** literals, `[T]()`, `Array<T>()`, `Array(repeating:count:)`, `Array(data)`, `Array(sliceOrArray)` · **Queries & slices:** `.count`, `.isEmpty`, `.first`, `.last`, `.startIndex`, `.endIndex`, `.indices`, index/range subscripts, `+`, `contains(_:)`, `firstIndex(of:)`, `distance(from:to:)`, `index(_:offsetBy:)`, `index(after:)`, `dropFirst`, `prefix`, `suffix` · **Mutations:** `append`, `append(contentsOf:)`, `insert(_:at:)`, `remove(at:)`, `removeFirst()`, `removeFirst(_:)`, `removeLast()`, `removeLast(_:)`, `swapAt(_:_:)`, `removeAll()`, `removeAll(where:)`, `reserveCapacity(_:)`. |
| `Foundation.Data` operations | **Init:** `Data()`, `Data(count:)`, `Data(capacity:)`, `Data([...])`, `Data(data)`, `Data(arraySlice)` · **Queries & slices:** `.count`, `.isEmpty`, `.startIndex`, `.endIndex`, `.first`, `.last`, `.starts(with:)`, `+`, byte and range subscripts (`Range<Int>` / `ClosedRange<Int>` / partial ranges), `prefix`, `dropFirst` · **Mutations:** `append`, `append(contentsOf:)`, `insert(_:at:)`, `removeFirst()`, `removeFirst(_:)` · **Closures & loops:** `allSatisfy`, `contains(where:)`, `firstIndex(where:)`, `lastIndex(where:)`, `zip(a, b).map`, `reduce`, `forEach`, `for byte in data`. |
| Collection closures | **Pure inline:** `map`, `compactMap`, `filter`, `allSatisfy`, `contains(where:)`, `first(where:)`, `firstIndex(where:)`, `lastIndex(where:)`, `zip(a, b).map`, `Array.removeAll(where:)`, `Dictionary.merging(_:uniquingKeysWith:)` · **Loop-lowered:** `reduce(_:_:)` (`Array`, `Range`, `ClosedRange`, `Data`, `String`), `forEach(_:)` (`Array`, `Data`), and immediately-invoked `{ ... }()`. |
| `Set<T>` operations | **Init:** literals, `Set()`, `Set(array)`, `Set(dict.keys)` · **Queries & algebra:** `.count`, `.isEmpty`, `.contains`, `.union`, `.intersection`, `.subtracting`, `.isSubset(of:)`, `.isSuperset(of:)`, `.isStrictSubset(of:)`, `.isStrictSuperset(of:)`, `.isDisjoint(with:)` · **Mutations:** `.formUnion` (`Set<T>` or `[T]`), `.insert`, `.remove`, `.removeAll()`. |
| `Dictionary<K, V>` operations | **Init:** `[:]`, `[K: V]()`, `Dictionary<K, V>()` (including typealiases), `[k: v]` literals · **Queries & merges:** `d[k]`, `.count`, `.isEmpty`, `.keys.contains(k)`, `.merging(_:uniquingKeysWith:)` · **Mutations:** `d[k] = v`, `d[k] = optV`, `d[k] = nil`, `.updateValue(_:forKey:)`, `.removeValue(forKey:)`, `.removeAll()`. |
| `String` operations | **`opaque`:** Unicode literals, `==`, `!=`, `.isEmpty`, `Set` / `Dictionary` / `Array` membership · **`asciiNoCR` adds:** `.count`, `+`, `<` / `<=` / `>` / `>=`, `.hasPrefix`, `.starts(with:)`, `.hasSuffix`, `.uppercased()`, `.lowercased()`, `.first`, `.last`, `.prefix(_:)`, `.dropFirst(_:)`, `.dropLast(_:)`, `Substring` / `String(sub)`, function-local `String.Index`, `Character`, `String(Character)`, `Array(string)`, `append`, `for c in str` / `str.reversed()`, and `Int(str)` / `T(str, radix:)` (`2...36`). |
| Tuples | `(a, b, ...)` construction, `.0` / `.label` projection, and `let (a, b) = ...` destructuring. |
| `Optional` operations | `nil`, `.none`, `.some(v)`, `Optional(v)`, implicit wrapping, implicit `nil` on `var x: T?`, `if let` / `guard let` / `while let`, `!`, `?.` property access and `?[]` subscripting (optional-chained method calls are rejected), `??`, and optional `switch`. |
| `Result` & `throws` | `.success(v)`, `.failure(e)`, `Result.get()`, exhaustive `switch`, `throw e`, `try expr` (including typed-to-untyped widening), `try? expr` (with optional flattening), and `do { ... } catch ...` (catch-all, `catch let e`, implicit `error`, and enum-case catches with automatic rethrow on typed `do`; downcast/pattern catches on untyped `do` are rejected). |
| Runtime assertions | `assert`, `precondition`, `fatalError`, `preconditionFailure`, `assertionFailure` (lowered to Dafny proof obligations; message strings and safe diagnostic interpolations are typechecked and erased). |
| Local mutation | `let` / `var` (including definite-init uninitialized locals and `let _ = ...`), reassignment (including `mutating` calls and `try` / `try?` `mutating` calls), compound assignment (`+=`, `-=`, `*=`, `/=`, `%=`, `&=`, `\|=`, `^=`, `<<=`, `>>=`), and nested struct/array/dictionary value-path updates. |
| Control flow | `if` / `else`, `guard`, `if case` / `guard case`, `switch`, `while` (requires explicit `//@ decreases`), `for i in lo..<hi` / `lo...hi` (including `.reversed()`), `for (a, b) in zip(...)`, `for x in xs` (over `Array`, `Data`, `asciiNoCR` `String`, `.reversed()`, and optional `where` filter), unlabeled loop `break` / `continue`, and explicit or single-expression implicit `return`. |

**Rejected statements and expressions:** `repeat`-`while`, labeled loop `break` / `continue`, `defer`, `try!`, `&+` / `&-` / `&*` wrapping operators, optional-chained method calls (`x?.method()`), `d[k, default: v]`, and escaping or mutating closures.

### Pure inline collection closures

Pure inline single-expression closures (with named parameters or `$0` / `$1`) are supported in **both** executable Swift bodies and `//@` specifications for:

- `Array<T>`: `map`, `compactMap`, `filter`, `allSatisfy`, `contains(where:)`, `first(where:)`, `firstIndex(where:)`, `lastIndex(where:)`, `removeAll(where:)` (body statements), and `zip(a, b).map`
- `ArraySlice<T>`: `map`, `compactMap`, `filter`, `allSatisfy`, `contains(where:)`, `first(where:)`
- `Foundation.Data`: `allSatisfy`, `contains(where:)`, `firstIndex(where:)`, `lastIndex(where:)`, and `zip(a, b).map`
- `String` (`asciiNoCR`): `map`, `compactMap`, `filter`, `allSatisfy`, `contains(where:)`
- `Dictionary<K, V>`: `merging(_:uniquingKeysWith:)`

Closure body rules (see [DESIGN.md](DESIGN.md#equality-hashing-collections-and-closures)):

- **Allowed:** Total value expressions over closure parameters and immutable outer bindings — field/tuple projection, comparisons, Boolean logic, checked arithmetic and bitwise operations, `if` / ternary / `switch` expressions, struct/enum/tuple/collection construction, ordered constant-bound ranges, constant-radix (`2...36`) integer parsing, and calls to `//@ pure` functions, methods, and computed properties.
- **Rejected (fail-closed):** Division and remainder (`/` and `%`), subscript indexing and slicing, force-unwrap (`!`), `try` / `try?`, mutation, capture lists, multi-statement closure bodies, non-`pure` calls, and first-class closure variables.
- **Lowering:** Checked for runtime safety via a quantified ghost block in executable code and rendered as transparent, zero-axiom Dafny quantifiers, comprehensions, and helpers (`SeqFilter`, `SeqCompact`, `SeqFirst`, `SeqFirstIndex`, `SeqLastIndex`).

### Integer model

| Entry Point | Default `integerModel` |
| --- | --- |
| Unconfigured single-file `gen` / `check` | `swiftChecked` |
| Configured module without `integerModel` | `swiftChecked` |

- `swiftChecked` (default) enforces signed 64-bit `Int` bounds (`SwiftInt`), exact fixed-width integer bounds, and `Int64.max` collection/string capacity bounds.
- `mathematical` (opt-in via `integerModel = "mathematical"` in `lemmaswift.toml`) maps `Int` to unbounded Dafny `int` and does **not** prove 64-bit `Int` overflow freedom.
- Specification arithmetic in `//@` clauses is mathematical in both models.
- Executable `/` and `%` truncate toward zero, require a nonzero divisor, and under `swiftChecked` exclude signed `min / -1` and `min % -1`. See [DESIGN.md](DESIGN.md#checked-integers-bitwise-operations-and-slices).

### Strings

Two text profiles are supported in `lemmaswift.toml` (see [DESIGN.md](DESIGN.md#strings-and-string-indices)):

- **`textProfile = "opaque"`:** Models any valid Swift Unicode `String` (including accents, smart quotes, CJK, Arabic, emoji, and `\r\n`) by its canonical NFC scalar sequence with **zero caller premise** and zero axioms. Admits arbitrary non-interpolated Unicode literals (NFC-normalized at translation time), `==`, `!=`, `.isEmpty`, `Set<String>`, `Dictionary<String, V>`, and `[String].contains`. Rejects `.count`, `+`, `.hasPrefix`, `.hasSuffix`, `Character`, and `String.Index` fail-closed.
- **`textProfile = "asciiNoCR"` (default):** Models non-CR ASCII strings with UTF-8 length `<= Int64.max`. Admits `==`, `!=`, `<`/`<=`/`>`/`>=`, `.count`, `.isEmpty`, `+`, `.hasPrefix`, `.starts(with:)`, `.hasSuffix`, `.uppercased()`, `.lowercased()`, `.first`, `.last`, `.prefix(_:)`, `.dropFirst(_:)`, `.dropLast(_:)`, `Substring` / `String(sub)`, `Character`, function-local `String.Index`, `Array(string)`, `append`, iteration, pure closures, and ASCII integer/radix parsing. Rejects non-ASCII and `\r` literals and requires callers to uphold the ASCII/no-CR boundary premise.

Under `asciiNoCR`, every `String.Index` is strictly **function-local** (`startIndex`, `endIndex`, `index(_:offsetBy:)`, `s[idx]`, `s[a..<b]`, `s[..<idx]`, `s[idx...]`, `s[...]`). For `==`, `!=`, subscripting, and slicing, indices must share the same unchanged `String` binding — equal string contents alone do not share an index origin, and mutating a `String` variable allocates a fresh origin. The verifier rejects `String.Index` in function parameters or return types, calls to other verified functions, stored properties, enum payloads, `Set` elements, and `Dictionary` keys.

String interpolation `\(...)` is rejected in verified string values and specifications under both profiles (permitted only inside ignored `//@ extern` diagnostic arguments and erased `assert` / `precondition` / `fatalError` messages).

## Contracts, ghost state, and workspaces

See [ANNOTATIONS.md](ANNOTATIONS.md) for complete `//@` placement, directive, and expression rules:

- **Declaration directives:** `//@ verify`, `//@ pure`, `//@ opaque` (with `//@ pure`), `//@ extern`, `//@ extern opaque(...)`, `//@ assume_final`, `//@ requires`, `//@ ensures`, `//@ decreases`, `//@ type`, `//@ contract`.
- **Loop directives:** `//@ invariant` (`while` and `for`), `//@ decreases` (required on `while`; rejected on `for`).
- **Statement directives:** `//@ assert`, `//@ assume` (emits `assume {:axiom}`), `//@ ghost let/var x[: T] = expr`, `//@ ghost x = expr`.
- **Specification dialect highlights:** Mathematical integer arithmetic, `\result` in `ensures`, `\old(expr)` in `mutating` methods, `\index` in `for` loops (sequence, range, and `zip`), `==>`, `<==>`, `?:`, `forall` / `exists` (`int` or `nat`), `perm(a, b)`, `.length` (alias for `.count`), calls to `//@ pure` declarations and pure inline collection combinators, and top-level exhaustive `switch` expressions.

Configured workspaces (`lemmaswift.toml`, supporting single-line and multi-line TOML string arrays with `#` comments and trailing commas; see [DESIGN.md](DESIGN.md#workspaces-proof-merging-and-audit-reconciliation)) provide:

- **`proofFiles = ["Relative/Proof.dfy", ...]`:** Includes standalone authored Dafny proof files in `dfyconfig.toml`, `lemmaswift check`, `dafny audit`, and `freshness`.
- **`compilationSources = [...]` and `stubModules = ["ModuleName:relative/Stub.swift", ...]`:** Supplies unverified peer Swift files for typechecking and isolated `.swiftmodule` stubs for unreached external imports (verified code and modeled nominals cannot reference stub symbols or types, and stubs cannot extend modeled stdlib/Foundation types; all inputs are SHA-256 hashed in `proof-manifest.json`).
- **Recursive validity propagation:** `SwiftData` and `swiftChecked` collection bounds propagate automatically through `Optional`, `Result`, tuples, collections, and modeled `struct` / `enum` payloads.
- **Additions-only `ProofMerge` and staged `dafny audit`:** Preserves authored `.dfy` proofs (including `_ensures` lemmas and `_pure` definitions) across regenerations, validates structural `ProofAdditions` rules, reconciles every `dafny audit` finding against authorized Swift trust directives, and maps Dafny diagnostics back to `proofRoot` and enclosing Swift declarations.

## Evidence and environment

The verification test gate is [`tools/check.sh`](../tools/check.sh), running 23 parallel shell test suites covering compiler bindings, positive and negative verification fixtures (including [`tools/fixtures/value-core.swift`](../tools/fixtures/value-core.swift)), soundness regressions, differential Swift-vs-Dafny runtime conformance ([`tools/test-conformance.sh`](../tools/test-conformance.sh)), naming, annotations, workspace planning/merge/freshness, compiler contexts, root proofs, tutorials, LemmaScript parity pairs, opaque types, untyped throws, radix parsing and closures, nominals, structs, enums, optionals, `contains`, `allSatisfy`, and `asciiNoCR`/`opaque` text profiles.

Validated on 64-bit macOS with Xcode 26.5 / Apple Swift 6.3.2 (and exercised on Apple Swift 6.4.x), SwiftSyntax 603.0.2, and Dafny 4.11.0. See [ARCHITECTURE.md](ARCHITECTURE.md#building-and-testing) for build and test commands.
