# Design: Value Semantics, Nominals, Pattern Matching, and Audited `//@ extern`

> **Status:** Implemented  
> **Reference:** [SUBSET.md §Stored structs and value methods](SUBSET.md#stored-structs-and-value-methods), [SUBSET.md §Enums and pattern matching](SUBSET.md#enums-and-pattern-matching), [SUBSET.md §Expressions and statements](SUBSET.md#expressions-and-statements)  
> **Implementation:** [`tools/src/Frontend/nominals.swift`](../tools/src/Frontend/nominals.swift), [`tools/src/Frontend/types.swift`](../tools/src/Frontend/types.swift), [`tools/src/Frontend/expressions.swift`](../tools/src/Frontend/expressions.swift), [`tools/src/Frontend/expressions-stdlib.swift`](../tools/src/Frontend/expressions-stdlib.swift), [`tools/src/Frontend/statements.swift`](../tools/src/Frontend/statements.swift), [`tools/src/Frontend/statements-switch.swift`](../tools/src/Frontend/statements-switch.swift), [`tools/src/Core/transform.swift`](../tools/src/Core/transform.swift)  
> **Tests:** [`tools/test-nominals.sh`](../tools/test-nominals.sh), [`tools/test-structs.sh`](../tools/test-structs.sh), [`tools/test-enums.sh`](../tools/test-enums.sh), [`tools/test-optionals.sh`](../tools/test-optionals.sh), [`tools/test-verification.sh`](../tools/test-verification.sh)

---

## 1. Value-Semantics Core Boundary

LemmaSwift targets Swift's pure value-semantics core (structs, enums, tuples, optionals, value collections, and stateless helpers) while keeping reference-aliasing heaps, mutable classes, and actors outside the verified boundary. Every admitted Swift nominal or control-flow construct lowers to immutable algebraic values and explicit state threading in Dafny — **zero heap allocation, zero `reads`/`modifies` framing axioms**.

---

## 2. Nominal Types (`struct`, `enum`, and Stateless `class` Owners)

### 2.1 Compiler-Keyed Nominal Catalog (`nominals.swift`, `types.swift`)

`NominalCatalog` indexes local `struct`, `enum`, `extension`, and `typealias` declarations by compiler USR rather than syntactic name. `NominalModels` lowers each reachable nominal on demand to a Dafny `datatype`:

- **`struct`:** One constructor whose fields match the compiler-ordered stored properties (preserving `static let` constant inlining and nested value types inside `struct`, `enum`, `extension SomeClass`, `extension Foundation.Data`, `extension Foundation.UUID`, `extension Swift.String`, and `extension <OpaqueType>`).
- **`enum`:** One Dafny constructor per compiler-bound case (fieldless, associated-value, generic, and `indirect` recursive).
- **Recursive datatypes:** While building a datatype whose fields or payloads mention itself (directly via `indirect enum` or through arrays/optionals), `NominalModels` emits a type-ID reference and leaves finiteness/inhabitance checking to Dafny's inductive datatype checker with zero axioms.
- **Stateless `class` owners:** Verified `static func` and stateless (`self`-free) instance methods on non-generic `class` declarations are admitted without modeling heap objects or reference identity (`private` `self`-free methods are admitted even on stateful non-generic classes; `final` or `//@ assume_final` methods require a fieldless class without stored/observer properties). Any attempt to read/write mutable class storage fails closed. `//@ assume_final` emits a `dafny audit`-visible `lemma {:axiom}` marker recording the non-override assumption.

### 2.2 Initializers (`init` / `init?` / `init!`)

Verified initializers lower to factory methods returning `Self` (for `init`) or `Option<Self>` (for `init?` / `init!`):

- **Synthesized memberwise initializers:** Verified by `NominalCatalog.construction` using the compiler-selected initializer USR and parameter-to-field matching, evaluating arguments strictly left-to-right.
- **Custom verified `init` / `init?` / `init!`:** Supports stored-property default values, prelude bindings and assertions, branching / `guard let` field-local initialization, loops, `return nil`, `self = ...` (for enums/structs), and `self.init(...)` / `.init(...)` delegation. (Verified computed properties also support `get throws` / `get throws(E)`.)

### 2.3 Raw-Value Enums

Enums with `Int`, fixed-width integer (`UInt8`..`UInt64`, `Int32`, `Int64`, `UInt`), or `String` raw types support:

- `.rawValue` lowered as an exhaustive match over all enum cases (retaining integer range obligations under `swiftChecked`);
- `EnumType(rawValue: x)` lowered as a single-evaluation chained conditional returning `Option<EnumType>` (zero axioms, using the module's text profile equality for `String` raw values).

---

## 3. Mutation Lowering: `mutating` Methods, `\old(...)`, and Value Paths

Swift's value semantics guarantee that mutating a local `struct`, array, dictionary, set, or `self` inside a `mutating func` never aliases another variable. [`statements.swift`](../tools/src/Frontend/statements.swift) and [`transform.swift`](../tools/src/Core/transform.swift) lower all mutation into immutable functional updates:

- **`mutating func` ABI:** A `mutating` method on `Self` takes `self_in: Self` and returns `(self: Self, res: ReturnType)` (or `(self: Self)` for `Void`, or `(self: Self, res: SwiftResult<ReturnType, E>)` when combined with `throws` — preserving `self` mutations along both `Ok` and `Err` paths).
- **`\old(expr)`:** Supported in `//@ ensures` and body invariants/assertions of `mutating` methods, evaluated against `self_in`.
- **Call-site threading:** `mutating` calls may appear as standalone statements, on the RHS of assignments, or directly inside `if`/`guard` boolean conditions and `== nil`/`!= nil` checks (`guard reader.read() != nil else { return false }`), updating the receiver variable in-place after evaluating arguments left-to-right.
- **Nested value paths (`pathUpdate`):** Assignments like `next.field = v`, `arr[i].field = v`, and `self.items[i].count += 1` lower through copy-on-write functional reconstruction (`arr := arr[i := arr[i].(field := v)]`) with explicit bounds checks on every index step.
- **Definite-initialization locals:** Uninitialized `let`/`var` locals (`var x: Int; if cond { x = 1 } else { x = 2 }`) are supported cleanly, with automatic loop validity invariants skipped on locals not yet initialized before loop entry.

---

## 4. `Optional` Single-Evaluation Lowering (`.optionalMatch`)

`Swift.Optional<T>` lowers to `datatype Option<+T> = None | Some(value: T)` (including nested `T??`). Rather than duplicating input expressions across null checks and unwrap branches, [`expressions.swift`](../tools/src/Frontend/expressions.swift), [`statements.swift`](../tools/src/Frontend/statements.swift), and [`transform.swift`](../tools/src/Core/transform.swift) funnel every branching optional form through one IR construct — **`.optionalMatch`**:

- **Forms unified:** nil coalescing (`a ?? b`), optional chaining (`a?.field`, `a?.method()`, `a?[i]`), `if let` / `guard let` / `while let`, and optional `switch`.
- **Single evaluation & short-circuiting:** `.optionalMatch` evaluates its input once, binds the unwrapped payload only in the `Some` arm, and evaluates the `None` fallback only when absent (preserving side-effect/trap short-circuiting on `??` and `?.`).
- **`guard let`:** Subsequent statements stay inside the `Some` branch, preserving Swift scoping and source offsets.
- **`while let`:** Evaluates the optional condition inside the loop body on each iteration and breaks on `None`, so Dafny checks invariants and termination accurately.
- **Forced unwrap (`!`):** Emits an explicit payload check (`assert x.Some?; x.value`) — never a silent fallback. Implicitly unwrapped optionals (`T!`) authorize unwrap only at compiler-selected uses requiring `T`.

---

## 5. Exhaustive `switch`, Pattern Matching, and Control Flow (`statements-switch.swift`)

Swift `switch` statements and expressions (in both bodies and specifications) lower to Dafny `match` expressions/statements or chained equality conditionals:

- **Enum & optional switches:** Grouped case patterns (`case .a, .b:`, including multi-case matching payload bindings), single-level nested enum/`Optional`/`Result` patterns on single-payload cases (`case .outer(.inner(let v)):`), payload bindings (`let`/`var`), `case let x:` catch-alls, wildcards (`_`), and `default`.
- **Tuple-pattern switches (`switch (a, b)`):** Evaluates each tuple element once left-to-right and lowers multi-element pattern arms cleanly.
- **Scalar, range & struct/opaque switches:** `switch` over integers (including `..<`, `...`, `..<hi`, `...hi`, `lo...` range patterns), `Bool`, `Character`, `String`, and `Equatable` structs / `opaque(equatable)` types (via `static let` / `UInt8(ascii:)` / verified pure static properties; custom `~=` is rejected globally).
- **`if case` / `guard case`:** Pattern-matching conditions over enums and payloads.
- **Unconditional `fallthrough` & unlabeled tail `break`:** Unconditional `fallthrough` into a non-binding case lowers by duplicating/sequencing the target arm body; unlabeled tail `break` (`default: break`) is accepted as an arm terminator. Conditional `fallthrough`, `fallthrough` into binding cases, `@unknown default`, and labeled/non-tail switch `break` are rejected fail-closed.
- **Non-capturing local `func` helpers:** Non-capturing, non-recursive local `func` declarations inside verified bodies are lowered inline without introducing closures or heap captures.

---

## 6. Custom Binary Operators (`<`, `-`, `+`, `^`), `Comparable`, and `min`/`max`

Verified value types may declare `//@ verify` `static func <`, `static func -`, `static func +`, and `static func ^` (custom `==`/`!=` remain rejected to preserve structural `Equatable` synthesis — see [DESIGN_STRUCTURAL_EQUALITY_GATE.md](DESIGN_STRUCTURAL_EQUALITY_GATE.md)).

Derived `Comparable` operators (`<=`, `>`, `>=`) and `Swift.min` / `Swift.max` are gated by SILGen witness-table verification (`verifyComparableDefaultWitnesses`, `SI-33`) and lower via left-to-right single-evaluation `.letIn` bindings matching Swift's exact standard-library definitions and tie-breaking semantics (e.g., `a <= b` lowers to `!(b < a)`, `min(a, b)` returns `a` on ties when `!(b < a)`) with zero axioms.

---

## 7. Runtime Traps and Audited `//@ extern` Boundaries

- **Swift runtime traps:** `Swift.assert(cond, ...)` and `Swift.precondition(cond, ...)` lower directly to `assert cond;` (proving production runtime checks never trap); `fatalError`, `preconditionFailure`, and `assertionFailure` lower to `assert false;` (proving unreachability).
- **Audited `//@ extern` declarations:** Functions, `static func`s, computed properties, stored `static let`/`static var` constants, and `Error`-type initializers annotated `//@ extern` emit `function {:axiom}` (when `//@ pure`) or `method {:axiom}` declarations with their authored contracts and skip body translation (stored `static let`/`static var` lower as 0-arg computed properties, never `const {:axiom}`). Every `//@ extern` stays explicitly visible to `dafny audit`.
- **Compiler-checked ignored-argument allowlist (`expressions-stdlib.swift`):** Many production iOS wrappers take diagnostic `@autoclosure` or default `#fileID`/`#function`/`#line` arguments (`owsPrecondition(cond, "msg")`, `Logger.warn(...)`). When an `//@ extern` call skips unmodeled diagnostic arguments, `validateIgnoredExternArgument` / `validateIgnoredExternExpr` / `isSafeInterpolatedExpression` (`SI-19`, `SI-34`) enforces a strict compiler-checked allowlist of pure, total expressions so an ignored diagnostic or interpolated expression can never silently hide a Swift runtime trap or mutation.
