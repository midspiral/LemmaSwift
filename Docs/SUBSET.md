# The verified subset (Value-Semantics Core)

This page lists the Swift types, operations, and contracts accepted by the
`tools/` verifier, together with their proof models and limits.

`gen` produces Dafny code for supported Swift. `check` also runs Dafny to verify
the contracts and generated safety obligations under the selected verification
model.

See the [tools guide](../tools/README.md) for commands and the
[codebase map](CODEBASE_MAP.md) for implementation entry points.

## Declarations and calls

- `//@ verify` selects a declaration for translation. Supported targets are:
  - free functions;
  - `struct` and `enum` instance methods, `static` methods, `mutating` methods, and `init` / `init?` / `init!` initializers (including stored-property default values and `self.init` delegation);
  - `extension Foundation.Data`, `extension Foundation.UUID`, `extension Swift.String`, and `extension <OpaqueType>` verified members (and `Foundation.Data` initializers `init` / `init?` delegating via `self.init(...)`);
  - stateless `static func` declarations on `class` owners (no instance/heap access), and stateless (`self`-free) instance methods on non-generic `class` owners when the method is `private` (even on stateful classes) or on fieldless non-generic `class` owners when the class or method is `final` (or explicitly annotated `//@ assume_final`, which emits an auditable `lemma {:axiom} <name>_assume_final()` visible to `dafny audit`);
  - verified computed properties (`//@ verify` on a getter `var name: T { ... }`, including `get throws` / `get throws(E)` and properties with an optional unverified `set`);
  - `Void`-returning functions and `mutating` methods.
- `//@ extern` on a function, `static func`, computed property, or stored `static let`/`static var` constant emits a trusted `function {:axiom}` or `method {:axiom}`
  with its contracts and skips body translation (visible to `dafny audit`). It is mutually exclusive with `//@ verify`. Supports default
  parameters (`#fileID`/`#function`/`#line`), `@autoclosure` diagnostic parameters (with a compiler-checked allowlist rejecting
  trapping/mutating ignored diagnostic arguments), `Void` calls, and `Never`-returning functions (`ensures false`).
- `//@ extern opaque`, `//@ extern opaque(equatable)`, and `//@ extern opaque(hashable)` on an empty `extension T {}` or non-generic `struct`/`enum`/`class` declare an audited uninterpreted Dafny type (`type {:axiom} T(!new)` or `type {:axiom} T(==, !new)`, visible to `dafny audit`), with `swiftc`-verified `Equatable`/`Hashable` conformance probes, zero structural leakage (no field reads, memberwise init, or `mutating` methods), and narrow explicit-allowlist support alongside `stubModules`. See [DESIGN_OPAQUE_TYPES.md](DESIGN_OPAQUE_TYPES.md).
- Selected declarations may have unconstrained generic parameters (`T`),
  `Equatable` / `Hashable` constraints (`T: Equatable`, `T: Hashable`, or generic
  `where` clauses `where T: Equatable`, lowered to Dafny `T(==)`), or constrained
  extensions with members (`extension Box where T == ConcreteType` / `where T: Equatable` /
  `where T: Hashable`, including `Void` generic arguments).
- Calls to selected free functions, value-type instance/static methods, and
  verified computed properties use the compiler-selected USR identity,
  including overload and shadowing decisions.
- A configured module can supply selected declarations and types across
  multiple files. This is not arbitrary imported-library verification.
- Calls inside specifications must target selected `//@ pure` functions,
  methods, or verified computed properties. Both labeled and unlabeled arguments
  are supported.

- Selected declarations may use Swift 6 typed throws (`throws(MyError)` where
  `MyError` is a modeled value type conforming to `Error`) or untyped `throws`
  (`any Swift.Error`, modeled via zero-axiom on-demand `datatype SwiftAnyError = AnyError`
  with equality/hashability disabled), including `//@ pure` throwing functions,
  `Void`-returning throwing functions, non-mutating methods, and `mutating`
  throwing methods (preserving `self` value updates on both `Ok` and `Err` paths).
  In `//@ ensures`, `\result` has type `Result<ReturnType, MyError>` (typed) or
  `Result<ReturnType, any Swift.Error>` (untyped; inspect via root `switch \result { case .success(let v): ...; case .failure: ... }`).
  `//@ extern` may also annotate non-failable `init(...)` on `Error`-conforming types
  (verified by `swiftc` `Error`-conformance probe, audited by `dafny audit`, with
  the compiler-checked allowlist in `validateIgnoredExternArgument` checking ignored diagnostic/interpolated arguments).
  See [DESIGN_THROWS.md](DESIGN_THROWS.md).

Function effects (`async`, `rethrows`),
`where` clauses beyond `Equatable`/`Hashable` and concrete same-type constraints, parameter packs, `inout`
parameters, variadic parameters, and
stateful (`self`-referencing) or non-`final`/non-`private` (without `//@ assume_final`) instance methods on classes, actors, protocols, or capturing/recursive nested functions are rejected.
(Non-capturing, non-recursive nested local `func` helpers inside verified bodies are supported by inline lowering. Default parameter values on verified declarations are verified universally over all argument values, and verified call sites may omit defaulted arguments.)

## Types

| Current source type | Verification representation and limits |
| --- | --- |
| `Bool` | Dafny `bool`. |
| `Int` | Integer representation selected by the integer model below; the exercised Swift target is 64-bit. |
| Fixed-width integers (`UInt8`, `UInt16`, `UInt32`, `UInt64`, `Int32`, `Int64`, `UInt`) | Checked subset types with exact bit-width bounds, `.min`/`.max`, checked arithmetic, bitwise/shift ops (`& \| ^ ~ << >>`), `T(_:)` / `T(exactly:)` / `T(bitPattern:)` / `T(truncatingIfNeeded:)`, `UInt8(ascii:)`, `isMultiple(of:)`, `.bigEndian`, `addingReportingOverflow` / `subtractingReportingOverflow`, `advanced(by:)`, and zero-axiom `T.random(in:)`. |
| `Foundation.Data` | `SwiftData(bytes: seq<SwiftUInt8>, startIndex: int)` preserving Foundation slice-index soundness (`Data.==` compares `.bytes`). Supports `Data()`, `Data(count:)`, `Data(capacity:)`, `Data([...])`, `Data(data)`, `Data(arraySlice)`, `+`, `.startIndex`, `.endIndex`, `.first`, `.last`, `.starts(with:)`, `append`, `append(contentsOf:)`, `insert(_:at:)`, `removeFirst()`, `removeFirst(_:)`, `prefix`, `dropFirst`, `allSatisfy`, `contains(where:)`, `firstIndex(where:)`, `lastIndex(where:)`, slicing (inline or via `Range<Int>`/`ClosedRange<Int>` values), `zip(a, b).map { ... }`, `reduce`, `forEach`, and `for byte in data`. |
| `Foundation.UUID` | Built-in `type SwiftUUID(==, !new)` emitted on demand (zero `dafny audit` findings). Supports value passing, struct/enum fields, `==`/`!=`, `Set<UUID>`, and `Dictionary<UUID, V>`. |
| Opaque types (`//@ extern opaque(...)`) | Audited `type {:axiom} Name(!new)` (`opaque`) or `type {:axiom} Name(==, !new)` (`opaque(equatable)`, `opaque(hashable)`), with `swiftc`-checked protocol conformances and zero field/init/mutation leakage. |
| `Range<T>` / `ClosedRange<T>` | `SwiftRange<T>` / `SwiftClosedRange<T>` (`..<` / `...`) for integer-like `T` with construction bounds, `.lowerBound`, `.upperBound`, `.isEmpty`, `.startIndex`/`.endIndex` (`Range`), `.contains(_:)`. |
| `String` & `Character` | `SwiftText` under `textProfile = "asciiNoCR"` (ASCII without `\r`; supports `Character`, `Array(string)`, `String.append(Character)`) or `textProfile = "opaque"` (arbitrary Unicode, canonical NFC equality). |
| Type parameter `T` | Dafny `T` (unconstrained) or `T(==)` (`T: Equatable` / `T: Hashable`). |
| `[T]` / `Array<T>` & `ArraySlice<T>` | `SwiftArray<T>` in checked mode (`seq<T>` in mathematical mode); slices (`a[i...]`, `a[..<i]`, `a[lo..<hi]`, `a[lo...hi]`, `a[...]`, `dropFirst`/`prefix`/`suffix`) produce fail-closed `ArraySlice` (usable via `Array(slice)`, `Data(slice)`, `.count`/`.isEmpty`/`.first`/`.last`, concatenation, `append(contentsOf:)`, and pure closures; raw `slice[i]` is rejected to prevent 0-index slice bugs). |
| `Set<T>` | `SwiftSet<T>` in checked mode (`set<T>` in mathematical mode) for any modeled `Hashable` element type. |
| `Dictionary<K, V>` | `SwiftMap<K, V>` in checked mode (`map<K, V>` in mathematical mode) for any modeled `Hashable` key and modeled value type. |
| Tuples `(A, B, ...)` | Dafny tuples with positional (`.0`, `.1`) and arbitrary labeled (`.label`, `.inserted`, `.partialValue`, `.overflow`) projection. |
| `T?` / `Swift.Optional<T>` | `Option<T> = None \| Some(value: T)` for any supported wrapped type, including nested optionals. |
| `Result<T, E>` | `SwiftResult<T, E> = Ok(value: T) \| Err(error: E)` for any supported success and error value types. |
| `any Error` / `Error` | On-demand zero-axiom `datatype SwiftAnyError = AnyError` (non-`Equatable`, non-`Hashable`; supports untyped `throws`, `Result<T, any Error>`, catch-all `do`/`catch`, typed→untyped widening, and `//@ extern` error initializers). |
| Local stored `struct` (non-generic or generic) | Named Dafny value datatype with compiler-identified stored fields and `static let` constant inlining. |
| Local `enum` (non-generic or generic) | Dafny datatype: associated-value sums, recursive `indirect` enums, and raw-value enums (`Int`, `Int32`, `Int64`, `UInt`, `UInt8`, `UInt16`, `UInt32`, `UInt64`, `String`; `Int8`/`Int16` are rejected). |

Unsupported types include floating point, first-class function values, mutable class instances, and actors. See [DESIGN_BROWNFIELD_IOS.md](DESIGN_BROWNFIELD_IOS.md) for the brownfield design decisions behind these models.

### Stored structs and value methods

A struct used by a selected declaration can contain stored fields of any
supported value type, including generic parameters (`struct History<State: Equatable>: Equatable`).
Nested type declarations and type-only files in a configured module are supported.

Supported operations:

- Pass, return, copy, replace, and compare (`==`/`!=` with synthesized `Equatable`)
  struct values.
- Read stored fields and verified computed properties (`//@ verify`).
- Construct values with the synthesized memberwise initializer or a verified local
  initializer (`init` / `init?`), including prelude bindings/assertions/guards,
  `self.init` delegation, and branching/`guard let` field-local initialization,
  evaluating arguments left-to-right.
- Declare and verify nested value types inside `extension SomeClass` and
  `extension Foundation.Data` containers, including unqualified references to
  ancestor-sibling nested types and compiler-resolved non-generic and
  specialized-generic `typealias`es.
- Mutate local struct fields and nested value paths (`next.field = v`,
  `arr[i].field = v`, `self.field = v` inside `mutating func`), lowered as
  immutable value updates.
- Call `//@ verify` instance methods, `static` methods, and `mutating` methods.

Computed properties without `//@ verify`, property wrappers/observers, `lazy`
storage, custom `static func ==`, extensions constrained on unsupported protocols
or non-type-parameter requirements, and
reference-valued fields are rejected. Empty conditional conformance extensions
(such as `extension Box: Codable where T: Codable {}`) and standard synthesized/marker
conformances (`Equatable`, `Hashable`, `Codable`, `Sendable`, `Identifiable`, etc.)
are permitted without disabling structural `Equatable` modeling.
Nominal boundary checks are scoped per modeled nominal type; benign Swift
attributes (`@frozen`, `@usableFromInline`, `@inlinable`, `@discardableResult`,
`@Sendable`, `@available`, `@MainActor`) are permitted.

### Enums and pattern matching

Supported enums include fieldless enums, associated-value enums, `indirect`
recursive enums, generic enums, and `Int`/`String` raw-value enums.

- Construct cases with `Type.case(...)`, contextual `.case(...)`, nullary `.case`,
  or verified enum `init` / `init?` (`self = .case(...)`).
- For raw-value enums (`Int`, fixed-width integers, `String`), access `.rawValue`
  and construct via `E(rawValue:)` (lowered with zero axioms).
- Compare enum values with synthesized `Equatable` (`==`/`!=`).
- Exhaustive `switch` statements and `switch` expressions in Swift bodies and
  specifications, including tuple-pattern switches (`switch (a, b)`), literal
  and integer range switches (`..<`, `...`, `..<hi`, `...hi`, `lo...`, `static let` /
  `UInt8(ascii:)` / verified pure static properties) over integers, `Bool`, `Character`,
  `String`, `Equatable` structs, and `opaque(equatable)` types, grouped enum case patterns
  (`case .a, .b:`, including multi-case arms with matching payload bindings), single-level
  nested enum/`Optional`/`Result` patterns on single-payload cases (`case .outer(.inner(let v)):`),
  payload bindings (`let`/`var`), `case let x:` catch-alls, wildcards (`_`), `default`,
  unconditional `fallthrough` into non-binding cases, and unlabeled tail `break` at the end
  of a switch arm (`default: break`).
- `if case` and `guard case` pattern matching conditions.
- Recursive value types (`indirect enum` / array-recursive structs) become
  ordinary inductive Dafny datatypes; Dafny checks structural termination and
  datatype inhabitance with zero axioms.

Custom `static func ==`, empty enums, defaulted payloads, `where` clauses,
multi-level nested non-tuple patterns, `@unknown default` in verified bodies, conditional
`fallthrough` (or `fallthrough` into a binding case), and non-tail or labeled
switch `break` are rejected.

## Expressions and statements

| Current path | Limits |
| --- | --- |
| Integer and Boolean literals; parameter/local references | Integer separators and signed `Int.min` literal spelling are supported. |
| `+ - * / %`, unary `-`, integer comparisons, `min`/`max` | Standard-library integer operations (`min`/`max` also supported on verified `Comparable` value types); see the integer model below. |
| Custom binary operators (`<`, `-`, `+`, `^`) & `Comparable` | Verified `static func <`, `-`, `+`, `^` on value types, plus SILGen-verified derived `Comparable` `<=`, `>`, `>=` lowered with left-to-right single evaluation. Custom `==`/`!=` remain rejected. |
| `&&`, `||`, `!`, `condition ? a : b`, `if` / `if let` / `switch` expressions | Short-circuit evaluation is preserved. |
| `==` / `!=` | `Int`, fixed-width integers, `Bool`, `Character`, `String`, same-origin `String.Index` under `asciiNoCR`, `Range`/`ClosedRange`, `Foundation.Data`, `Foundation.UUID`, `//@ extern opaque(equatable)` / `opaque(hashable)` types, `Equatable`-constrained generics, synthesized-`Equatable` structs/enums, tuples, arrays, sets, dictionaries, `Optional`, and `Result`. Custom `==` on modeled nominals is rejected. |
| Calls | Compiler-bound free functions, instance/`static`/`mutating` methods, and verified computed properties (including contextual implicit-member `.staticProp` / `.staticLet` syntax and omitted default arguments). |
| `Array` operations | Literals, `[T]()`, `Array<T>()`, `Array(repeating:count:)`, `Array(data)`, `Array(arr)`, `.count`, `.isEmpty`, `.first`, `.last`, `.startIndex`, `.endIndex`, `.indices`, subscripts, `+`, `append`, `append(contentsOf:)`, `insert(_:at:)`, `remove(at:)`, `removeFirst(_:)`, `removeLast()`, `removeLast(_:)`, `swapAt(_:_:)`, `removeAll()`, `removeAll(where:)`, `reserveCapacity(_:)`, `firstIndex(of:)`, `lastIndex(where:)`, `distance(from:to:)`, `index(_:offsetBy:)`, `index(after:)`, `Array(a.dropFirst(...))`, `Array(a.prefix(...))`, `Array(a.suffix(...))`, `Array(a[lo..<hi])`, `.contains(x)`. |
| Collection closures | Pure `map`, `compactMap`, `filter`, `allSatisfy`, `contains(where:)`, `first(where:)`, `firstIndex(where:)`, `lastIndex(where:)`, `zip(a, b).map` (on `[T]`, `ArraySlice<T>`, `Data`, and `asciiNoCR` `String` where supported), plus inline `reduce(_:_:)` (on `[T]`, `Range`, `ClosedRange`, `Data`, `String`), `forEach(_:)` (on `[T]`, `Data`), and immediately-invoked closures `{ ... }()`. |
| `Set<T>` operations | Literals, `Set()`, `Set(arr)`, `Set(dict.keys)`, `.count`, `.isEmpty`, `.contains`, `.union`, `.intersection`, `.subtracting`, `.isSubset(of:)`, `.isSuperset(of:)`, `.isStrictSubset(of:)`, `.isStrictSuperset(of:)`, `.isDisjoint(with:)`, `.formUnion` (accepting `Set<T>` or `[T]`), `.insert`, `.remove`, `.removeAll()`. |
| `Dictionary<K, V>` operations | `[:]`, `[K: V]()`, `Dictionary<K, V>()` (and typealiased empty initializers), `[k: v]` (large distinct literal dictionaries lowered via zero-axiom opaque `MapFromSeq`), `d[k]`, `d[k] = v`, `d[k] = optV`, `d[k] = nil`, `.updateValue(_:forKey:)`, `.removeValue(forKey:)`, `.removeAll()`, `.count`, `.isEmpty`, `.keys.contains(k)`, `.merging(_:uniquingKeysWith:)` (inline total 2-arg closure). |
| `String` (`opaque` / `asciiNoCR`) | Under `opaque`: any Unicode literal, `==`, `!=`, `.isEmpty`, `Set`/`Dictionary`/array membership. Under `asciiNoCR`: adds `.count`, `+`, lexicographic `<`/`<=`/`>`/`>=` (`AsciiLexLess` with zero-axiom strict total order lemma), `.hasPrefix`, `.starts(with:)`, `.hasSuffix`, `.uppercased()`, `.lowercased()`, `.first`, `.last`, `.prefix(_:)` / `.dropFirst(_:)` / `.dropLast(_:)` / `Substring` / `String(sub)`, function-local `String.Index` (`startIndex`, `endIndex`, `index(_:offsetBy:)`, `[...]`, `[..<n]`, `[n...]`, `[a..<b]`, `[n]`), `Character` (incl. 1-char literals), `String(Character)`, `Array(string)`, `String.append(Character)`, `String.append(String)`, `for c in str`, `for c in str.reversed()`, and pure ASCII `Int(str)`/`T(str)`/`T(str, radix: r)` (`2...36`). |
| Tuples | `(a, b, ...)` construction and positional (`.0`, `.1`, ...) or labeled (`.label`) projection. |
| `Optional` operations | `nil`, `.none`, `.some(v)`, `Optional(v)`, implicit wrapping, `var x: T?` implicit `nil`, `if let`/`guard let`/`while let`, `!`, `?.`/`?[]`, `??`, optional `switch`. |
| `Result`, typed `throws(E)` & untyped `throws` | `.success(v)`, `.failure(e)`, `Result.get()`, exhaustive `switch` on `Result`, `throw e` (evaluating modeled errors or audited `//@ extern` error initializers), `try expr` (including typed→untyped widening), `try? expr` (with optional flattening), `do { ... } catch ...` (catch-all, `catch let e`, implicit `error`; enum case patterns with automatic rethrow on typed `do`; downcast/pattern catches on untyped `do` rejected fail-closed). |
| Runtime assertions | `assert`, `precondition`, `fatalError`, `preconditionFailure`, `assertionFailure` (lowered to Dafny proof obligations; message strings/interpolations are checked for safety and erased). |
| Bindings & mutation | `let`/`var` (including definite-init uninitialized locals, `let _ = ...`, and tuple destructuring `let (a, b) = ...`), reassignment (including mutating method calls, `try`/`try?` mutating calls, and collection mutations on the RHS), compound assignment (`+=`, `-=`, `*=`, `/=`, `%=`, `&=`, `\|=`, `^=`, `<<=`, `>>=`), local struct/array path updates. |
| Control flow | `if`/`else if`/`else`, `guard`, `if case`/`guard case`, `switch` (enums, `Optional`, `Result`, tuples, structs/`opaque(equatable)`, and literal/range switches over integers/`Bool`/`Character`/`String`, including unconditional `fallthrough` and unlabeled tail `break`), `while`, `for i in lo..<hi`, `for i in lo...hi`, `for (a, b) in zip(...)`, `for x in xs` (including `Data`, `String`, `.reversed()`, and `where` clauses), unlabelled `break`/`continue`, `return` / implicit return. |

`repeat`, labelled loop control, `defer`, `try!`, throwing initializers, and escaping or mutating closures are rejected.

### Pure inline collection closures

`[T]` supports standard-library `map`, `filter`, `allSatisfy`, `contains(where:)`,
`first(where:)`, `firstIndex(where:)`, and `zip(a, b).map { ... }` (on `[T]` and `Data`)
in both Swift bodies and specifications when given a single-expression inline closure
(named parameter(s) or `$0`/`$1`). Inside `for x in seq` sequence loops, `\index`
refers to the zero-based iteration count in `//@ invariant` and `//@ assert` clauses.

- Allowed inside the closure body: total value expressions over the element and
  immutable captures — field reads, comparisons, Boolean logic, arithmetic,
  `if`/ternary/`switch` expressions, tuple/struct/enum construction, and calls
  to `//@ pure` functions/methods.
- Rejected (fail-closed): division/modulo, array indexing, force-unwrap,
  mutation, capture lists, multiple statements, non-`pure` calls, `inout`,
  `throws`, callback variables, and user-defined overloads.
- Lowered to transparent, zero-axiom Dafny quantifiers and helper functions
  (`SeqFilter`, `SeqFirst`, `SeqFirstIndex`).

### Integer model

| Entry point | Default |
| --- | --- |
| Unconfigured single-file `gen` / `check` | `swiftChecked` |
| Configured module, without an `integerModel` entry | `swiftChecked` |

- `swiftChecked` (default) proves 64-bit signed integer bounds and checked array growth.
- `mathematical` (explicit opt-in via `integerModel = "mathematical"`) uses unbounded integers and does **not** prove Swift overflow safety.
- Specification arithmetic is mathematical in both models.
- Division/remainder truncate toward zero; executable division requires a nonzero
  divisor (and excludes `Int.min / -1` under `swiftChecked`).

### Strings

Two text profiles are supported in `lemmaswift.toml`:

- `textProfile = "opaque"` (see [DESIGN_SWIFT_STRINGS.md](DESIGN_SWIFT_STRINGS.md#3-the-opaque-text-profile-canonical-unicode-strings)): models any
  valid Swift Unicode `String` (including smart quotes, accents, CJK, Arabic,
  emoji, and `\r\n`) by its canonical NFC scalar sequence with **zero caller
  premise**, zero Unicode tables, and zero Dafny axioms. Admits `==`, `!=`,
  `.isEmpty`, `Set<String>`, `Dictionary<String, V>`, `[String].contains`, and
  arbitrary non-interpolated Unicode string literals (NFC-normalized at
  translation time). Rejects `.count`, `+`, `.hasPrefix`, and `.hasSuffix`
  fail-closed.
- `textProfile = "asciiNoCR"` (current default): models ASCII strings without
  `\r` and with bounded UTF-8 length. Admits `==`, `!=`, `.count`, `.isEmpty`,
  `+`, `.hasPrefix`, `.hasSuffix`, `.dropFirst(_:)` / `Substring` / `String(sub)`,
  `Character`, `Array(string)`, and `String.append(Character)` with additive
  length semantics; rejects non-ASCII and `\r` literals and requires callers to
  uphold the ASCII/no-CR premise at the boundary.

Under `asciiNoCR`, keep each `String.Index` inside the function that creates it.
For `==` and `!=`, both indices must come from the same unchanged text binding.
Equal contents alone do not establish that two slices share an index origin.
The verifier rejects indices in function signatures, calls to other verified
functions, stored properties, enum payloads, set elements and dictionary keys.

String interpolation is rejected under both profiles (`Character` is rejected under `opaque`).

## Contracts, ghost state, and workspaces

Supported directives:

- Declaration directives: `//@ verify`, `//@ pure`, `//@ opaque` (on `//@ pure`), `//@ extern`, `//@ extern opaque(...)`, `//@ assume_final`,
  `//@ requires`, `//@ ensures`, `//@ decreases`, `//@ type`, `//@ contract`.
- Loop directives (before loop or at loop body prefix):
  `//@ invariant` (`while` and `for`), `//@ decreases` (`while` loops only — rejected on `for` loops because the range supplies termination).
- Statement directives (before a statement or at block end):
  `//@ assert`, `//@ assume` (emits `assume {:axiom}`),
  `//@ ghost let/var x[: T] = expr`, `//@ ghost x = expr`.

Specification expressions support (see [ANNOTATIONS.md](ANNOTATIONS.md) for the full specification dialect):

- `\result` in postconditions, `\old(...)` in `mutating` methods, `\index` in `for` loops (sequence, range, and `zip`), `?:`, `==>` (implication), `<==>` (equivalence),
  `==`/`!=`, `nil`, `.length` (alias for `.count`);
- `forall(i, p)` / `exists(i, p)` (`int` or `nat` binders);
- `perm(a, b)` (multiset permutation `multiset(a) == multiset(b)`);
- calls to `//@ pure` functions/methods/computed properties and pure collection
  combinators (`map`/`compactMap`/`filter`/`allSatisfy`/`contains`/`first`/`firstIndex`/`lastIndex`/`zip.map`/`Dictionary.merging`);
- exhaustive `switch` expressions.

Configured workspaces (`lemmaswift.toml`, supporting both single-line and multi-line TOML arrays with `#` comments and trailing commas) support:

- `proofFiles = ["Relative/Proof.dfy", ...]` to include standalone authored
  Dafny proof files in `dfyconfig.toml`, `lemmaswift check`, and `freshness`.
- `compilationSources = [...]` for unverified peer Swift files compiled for
  typechecking only, and `stubModules = ["ModuleName:relative/path/Stub.swift", ...]`
  for unreached external imports with fail-closed isolation guardrails (verified
  signatures, bodies, specs, and nominals may never reference symbols or types
  from a stub module, and stub modules may not extend modeled stdlib/Foundation
  types; stub sources are hashed in `proof-manifest.json` for freshness).
- Structural `SwiftData` and collection length/index validity invariants under
  `swiftChecked` are propagated recursively through `Optional`, `Result`,
  tuples, and modeled `struct` fields.
- Additions-only `ProofMerge` anchored by declaration signature so authored
  proofs (including companion `*_ensures` lemmas and `*_pure` slots) survive
  regeneration while preventing generated obligations from being weakened.
  (`//@ pure` postconditions are emitted on companion `lemma <name>_ensures`
  rather than on `function <name>` so postconditions that require induction or
  case splits can be proved in `.dfy`; callers can invoke `<name>_ensures` or
  add `ensures` in `.dfy` when needed. When paired with `//@ opaque`, LemmaSwift
  instead emits `function {:opaque}` with `ensures` directly on the function and
  `reveal <name>();` inside `by method`, keeping the body hidden from callers
  until explicitly revealed in Dafny proofs with zero `dafny audit` findings.)
- Source-located frontend diagnostics (`file:line:column`) and Dafny failure
  mapping back to `proofRoot` and enclosing Swift declarations.

## Evidence and environment

The verification gate is [tools/check.sh](../tools/check.sh) (23 shell test suites covering compiler
bindings, positive/negative verification fixtures including
[value-core.swift](../tools/fixtures/value-core.swift), soundness regressions,
differential conformance, naming, annotations, workspace planning/merge/freshness,
compiler contexts, root proofs, tutorials, paired LemmaScript proofs, opaque types,
untyped throws, radix/closures, nominals, structs, enums, optionals, `contains`,
`allSatisfy`, and `asciiNoCR`/`opaque` text).
Validated on 64-bit macOS with Xcode 26.5 / Apple Swift 6.3.2 (and exercised on
Apple Swift 6.4.x), SwiftSyntax 603.0.2, and Dafny 4.11.0.
