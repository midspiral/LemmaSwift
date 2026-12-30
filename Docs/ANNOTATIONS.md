# Annotations and Specification Language

LemmaSwift specifications live inside `//@` line comments. The Swift compiler ignores them completely—adding zero runtime dependencies or overhead—while `lemmaswift` parses them, typechecks them against your enclosing Swift scope via `swiftc` and SourceKit, and lowers them into Dafny contracts and proof steps.

See [SUBSET.md](SUBSET.md) for the Swift types and operations admitted in verified code and contracts, and [SEMANTICS.md](SEMANTICS.md) for the formal proof claim and trust model.

---

## Placement Rules

Placement is enforced syntactically over the original Swift token stream ([`tools/src/Compiler/annotations.swift`](../tools/src/Compiler/annotations.swift)):

- **Own-line comments only:** Every `//@` directive must occupy its own line, preceded only by spaces or tabs. Trailing `//@` comments after Swift code on the same line are rejected.
- **Contiguous attachment (no orphan comments):** Directives attach across uninterrupted `//@` lines immediately preceding their target. A blank line or ordinary `//` comment breaks attachment, and any unattached `//@` comment fails closed with an `orphan specification` error rather than being silently ignored.
- **Declarations:** On functions, methods, initializers (`init` / `init?` / `init!`), and computed properties (above `var`, at the start of `{ ... }`, or above/inside an explicit `get { ... }`), declaration directives may be written immediately above the declaration, as an uninterrupted prefix at the start of its body, or split across both. When both are used, leading clauses come first in source order, followed by body-prefix clauses.
  - *Restrictions:* `//@ extern` must appear **above** the declaration (never inside a body prefix, and on a protocol property requirement rather than its `get` accessor). `//@ extern opaque(...)` may only appear above a `struct`, `enum`, `class`, or empty `extension` declaration. Stored `static let` / `static var` properties accept declaration directives above the property; non-static stored properties without accessors and `protocol` declarations accept only `//@ contract`. Nested local `func` helpers inside a body reject all declaration annotations (use `//@ assert` inside the local function body instead).
- **Loops:** `//@ invariant` and `//@ decreases` (on `while` loops) may appear immediately above the loop, as an uninterrupted prefix at the start of the loop's `{ ... }` body, or split across both (`invariant` clauses compose; writing two `decreases` clauses on one loop is an error).
- **Nested-construct disambiguation:** When an enclosing function or loop body begins immediately with an inner loop, body-prefix annotations at the opening brace belong to the **enclosing** construct. Place the inner loop's annotations at the start of the inner loop's body:

```swift
while outer < limit {
  //@ invariant outer <= limit
  //@ decreases limit - outer
  while inner < limit {
    //@ invariant inner <= limit
    //@ decreases limit - inner
    inner += 1
  }
  outer += 1
}
```

The same rule ensures that `//@ decreases` at the top of a recursive function body applies to the function even when its first statement is a loop.

- **Statements and block ends:** `//@ assert`, `//@ assume`, and `//@ ghost` attach immediately above a statement in a code block, accessor block, or `switch` case arm, or immediately before the closing `}` of a code block.

---

## Declaration Directives

| Directive | Argument | Meaning |
| --- | --- | --- |
| `//@ verify` | — | Translate and prove this function, method, `init` / `init?` / `init!`, or computed property (including `get throws` and properties with an unverified `set`). Without `//@ verify` or `//@ extern`, contracts remain unverified documentation. |
| `//@ pure` | — | Make the declaration callable inside specifications. Lowers an executable body to a Dafny `function ... by method { ... }`. |
| `//@ opaque` | — | Requires `//@ pure` (incompatible with `//@ extern`). Emits `function {:opaque}` with `ensures` directly on the function header and `reveal <name>();` in `by method`, hiding the body from callers (`0` `dafny audit` findings). |
| `//@ requires` | `<bool-expr>` | Precondition that callers must establish. Repeatable. |
| `//@ ensures` | `<bool-expr>` | Postcondition promised on return. `\result` names the return value. Repeatable. |
| `//@ decreases` | `<int-expr>` | Integer termination measure that strictly decreases (bounded below by `0`) on recursive calls. At most one per declaration. |
| `//@ type` | `<target> int\|nat` | Refine a Swift `Int` parameter, initialized local, or `\result` to Dafny `int` or `nat`. Repeatable for distinct targets. |
| `//@ extern` | — | Skip body translation and emit an audited `function {:axiom}` or `method {:axiom}` with its contracts (for non-mutating functions, computed properties, stored `static let` / `static var`, or non-failable `Error` `init`s). Mutually exclusive with `//@ verify`. |
| `//@ extern opaque` | `opaque` \| `opaque(equatable)` \| `opaque(hashable)` | On a non-generic nominal type or empty `extension T {}`, emit an audited uninterpreted Dafny value type (`type {:axiom}`) with `swiftc`-verified conformance probes. |
| `//@ assume_final` | — | Requires `//@ verify`. Brownfield opt-in for a non-`final`, non-`private` stateless (`self`-free) instance method on a fieldless non-`final` `class`; verifies the body and emits `lemma {:axiom} <name>_assume_final()` so `dafny audit` records the non-override assumption. |
| `//@ contract` | `<prose>` | Human-readable summary comment; parsed for attachment hygiene and never proved. Repeatable. |

### Directive Compatibility and Integer Refinements

- **Singleton rules:** `verify`, `pure`, `opaque`, `extern`, `assume_final`, and `decreases` may each appear at most once per declaration. `verify` and `extern` cannot be combined; `opaque` requires `pure` and rejects `extern` (and when `extern` is paired with `pure`, `Never` returns and omitted unmodeled/defaulted parameters are disallowed); `assume_final` requires `verify` and is rejected on `final`, `private`, `static`, stateful-class, or non-class declarations. See [DESIGN.md](DESIGN.md#external-boundaries-opaque-types-and-stub-modules).
- **Integer refinements (`//@ type`):** Refines how an `Int` binding is typed in Dafny without altering Swift's runtime `Int`:

```swift
//@ verify
//@ type count nat
//@ type \result nat
func doubleCount(_ count: Int) -> Int { ... }
```

`nat` constrains the binding to nonnegative integers (`>= 0`); `int` uses the module's `integerModel` (`SwiftInt` under `swiftChecked`, unbounded `int` under `mathematical`). Valid targets are `\result` (when the return type is `Int`) and uniquely named parameters or initialized `let` / `var` locals of type `Int` in functions, methods, and initializers (computed properties allow `\result` only; shadowed, uninitialized, duplicate, or non-`Int` targets are rejected).

---

## Loop and Statement Directives

| Directive | Argument | Meaning |
| --- | --- | --- |
| `//@ invariant` | `<bool-expr>` | Loop invariant checked on entry and preserved by every iteration of a `while` or `for` loop. Repeatable. |
| `//@ decreases` | `<int-expr>` | Termination measure for a `while` loop (at most one per loop). **Required** on `while` loops; **rejected** on `for` loops (whose range or sequence supplies termination). |
| `//@ assert` | `<bool-expr>` | Proof obligation that Dafny must discharge at this program point. |
| `//@ assume` | `<bool-expr>` | Unchecked premise at this program point; emits `assume {:axiom}` and surfaces in `dafny audit`. |
| `//@ ghost let` / `//@ ghost var` | `<name>[: <Type>] = <expr>` | Declare a proof-only local Dafny `ghost var` (typechecked by `swiftc` and erased at Swift runtime). |
| `//@ ghost` | `<name> = <expr>` | Reassign a previously declared ghost variable in scope with a value of matching type. |

---

## Specification Expressions

Each contract, invariant, assertion, or ghost right-hand side is a single expression parsed with Swift's grammar extended by LemmaSwift's proof operators ([`tools/src/Compiler/spec.swift`](../tools/src/Compiler/spec.swift), [`tools/src/Compiler/resolve-specs.swift`](../tools/src/Compiler/resolve-specs.swift)):

- **Mathematical integer arithmetic:** `+`, `-`, `*`, `/`, `%`, and unary `-` in specifications always operate over unbounded mathematical integers (`int`), even when the module's executable code uses `swiftChecked`. You can write `//@ requires a + b <= Int.max` directly without the specification itself overflowing.
- **Logical operators and precedence:** Standard Swift operator precedences apply from tightest to loosest, with two right-associative proof operators inserted between ternary `?:` and function arrow `->`:
  1. Postfix projections/calls/subscripts, prefix `!` / `-` / `~`
  2. Bitwise shifts (`<<`, `>>` — `BitwiseShiftPrecedence`)
  3. Multiplicative and bitwise AND (`*`, `/`, `%`, `&` — `MultiplicationPrecedence`)
  4. Additive and bitwise OR/XOR (`+`, `-`, `|`, `^` — `AdditionPrecedence`)
  5. Range formation (`..<`, `...` — `RangeFormationPrecedence`)
  6. Non-chaining comparisons (`==`, `!=`, `<`, `<=`, `>`, `>=` — `ComparisonPrecedence`)
  7. Conjunction `&&`, then disjunction `||`
  8. Ternary conditional `cond ? thenExpr : elseExpr` (right-associative)
  9. Implication `==>` (right-associative: `p ==> q ==> r` means `p ==> (q ==> r)`)
  10. Equivalence `<==>` (right-associative, `Bool` operands only)

  Prefer separate `//@ requires`, `//@ ensures`, or `//@ invariant` lines over one large `&&` chain so Dafny reports pinpoint diagnostics per clause.

- **Proof escapes (`\result`, `\old`, `\index`):**
  - `\result` is valid only in `//@ ensures`. For throwing declarations (`throws(E)` or `throws`), `\result` has type `Result<ReturnType, E>` or `Result<ReturnType, any Swift.Error>` (`Result<Void, ...>` for `Void` throwing functions). For `init?`, `\result` has type `Self?`; for non-failable `init`, `Self`.
  - `\old(expr)` evaluates `expr` in the entry state (pre-state `self` and initial parameters, not locals or ghost variables) inside `//@ ensures` and body proof directives of `mutating` methods.
  - `\index` names the zero-based `Int` iteration count inside `for` loops (over sequences `for x in xs`, ranges `lo..<hi` / `lo...hi` / `.reversed()`, and `zip(...)`) in `//@ invariant`, `//@ assert`, `//@ assume`, and `//@ ghost`.
  - Swift key paths (`\Type.property`) and other backslash escapes are rejected.

- **Quantifiers and built-in specification helpers:**
  - `forall(i, predicate)` and `exists(i, predicate)` quantify `i` over Dafny `int` by default.
  - `forall(i: nat, predicate)` and `exists(i: int, predicate)` specify an explicit `int` or `nat` binder domain (`_` wildcard binders and standalone Swift closures are rejected).
  - `perm(a, b)` states multiset permutation equality (`multiset(a) == multiset(b)`) for two `[T]` arrays of the same equality-supporting element type.
  - `.length` is accepted in specifications as an alias for `.count` on `Array`, `Set`, `Dictionary`, and `asciiNoCR` `String`.

- **Calls, literals, and `switch` expressions:**
  - Specification calls may target `//@ pure` functions, methods, and computed properties (with labeled or unlabeled arguments), struct/enum constructors, and pure inline collection combinators (`map`, `compactMap`, `filter`, `allSatisfy`, `contains(where:)`, `first(where:)`, `firstIndex(where:)`, `lastIndex(where:)`, `zip(a, b).map`, `Dictionary.merging(_:uniquingKeysWith:)`).
  - Equality uses `==` and `!=` (`===` and `!==` are rejected); optional absence uses `nil`.
  - String literals must be single-line `"..."` literals without `\(...)` interpolation, raw `#"..."#` delimiters, or multiline `"""` quotes; escapes `\n`, `\r`, `\t`, `\"`, `\\`, and `\u{...}` are decoded by Swift's rules and validated against the active `textProfile`. Regex literals and assignments are rejected.
  - An exhaustive `switch` expression (one expression per case arm; no `where` guards or multi-level nested non-tuple patterns) can serve as the complete specification expression:

```swift
enum ParseError: Error, Equatable { case empty, overflow }

//@ verify
//@ ensures switch \result { case .success(let v): v >= 0; case .failure(let e): e == .empty || e == .overflow }
func parseNonNegative(_ text: String) throws(ParseError) -> Int { ... }
```

---

## Pure Functions and Proof Patterns

### Writing Checked Overflow Bounds

Under the default `swiftChecked` model, executable `Int` operations must stay within `[-2^63, 2^63 - 1]` and collection sizes within `Int64.max`:

- **Midpoints and differences:** State `//@ requires 0 <= lo && lo <= hi` and compute `lo + (hi - lo) / 2` in Swift rather than `(lo + hi) / 2`, which overflows when `lo + hi > Int.max`.
- **Nonlinear products (`a * b`):** Z3 does not automatically deduce `a * b <= 1_000_000_000_000` from separate bounds `0 <= a <= 1_000_000` and `0 <= b <= 1_000_000`. State the product bound directly (`//@ requires a * b <= Int.max`), bound one factor by a constant, or discharge the product bound with a small inductive helper lemma in `proofFiles`.
- **Collection growth and dictionary merges:** Appending to an array requires room below `Int.max` (`//@ requires xs.count < Int.max`). For `a.merging(b, uniquingKeysWith: ...)`, LemmaSwift automatically invokes `MapKeysUnionBound`, so `//@ requires a.count + b.count <= Int.max` suffices.

### Transparent vs. Opaque Pure Functions

Choose between transparent and opaque pure functions based on whether callers need automatic body unfolding:

- **Transparent `//@ pure` (default):** Emits an open Dafny `function` whose definition callers can unfold directly. Any `//@ ensures` clauses are emitted on a companion `lemma <name>_ensures(...)` rather than on the `function` header so inductive or case-split proofs can be written in `.dfy` without blocking translation; callers that need the postcondition invoke `<name>_ensures(...)`. If the Swift body uses loops that are not auto-derived into a single logical expression, LemmaSwift emits a bodyless `function <name>_pure(...)` slot in `.dfy` for you to define, and Dafny's `by method` block proves your logical expression matches the imperative Swift body.
- **Opaque `//@ pure` (`//@ pure` + `//@ opaque`):** Emits `function {:opaque}` with `//@ ensures` placed **directly on the function header** and `reveal <name>();` inside `by method` (`0` `dafny audit` findings). Use `//@ opaque` for large or recursive specifications where callers should rely on postconditions without unfolding the function body in Z3.

### Sequence Prefix Loop Invariants

When verifying a `for` loop over a sequence or range, relate the accumulator to the processed prefix `0 ..< \index` and trigger array/sequence quantifiers via indexing (`xs[k]`) rather than element membership:

```swift
//@ verify
//@ ensures \result <==> forall(k, 0 <= k && k < xs.count ==> xs[k] >= 0)
func allNonNegative(_ xs: [Int]) -> Bool {
  for x in xs {
    //@ invariant 0 <= \index && \index <= xs.count
    //@ invariant forall(k, 0 <= k && k < \index ==> xs[k] >= 0)
    if x < 0 { return false }
  }
  return true
}
```

Index-quantified invariants (`0 <= k && k < \index ==> P(xs[k])`) match `xs[\index]` immediately on each step without extra membership lemmas.

### Authored Proof Additions and Standalone Proof Files

- **Local proof hints vs. standalone `proofFiles`:** Add local assertions, `_ensures` lemma bodies, and `_pure` definitions directly to the generated `.dfy` file under `proofRoot` (never edit `.dfy.gen`; `ProofMerge` preserves `.dfy` additions across `lemmaswift check` and `regen`). Put multi-function algebraic, refinement, or data-structure theorems in standalone `proofFiles = ["Invariants.dfy"]` in `lemmaswift.toml` so generated `.dfy` files remain concise.
- **Keeping large Dafny 4.11 proofs fast and warning-free:**
  - Add `{:isolate_assertions}` and explicit `return;` statements at the end of each branch on large multi-arm inductive lemmas so Z3 checks each case as a small independent query.
  - Omit `(==)` on ghost `lemma` type parameters (`lemma PreservesValid<T>(...)` rather than `lemma PreservesValid<T(==)>(...)`), because Dafny 4.11 rejects redundant equality bounds on ghost lemmas under `--allow-warnings=false`.
  - Configured `lemmaswift check` runs `dafny audit` automatically and fails on any unauthorized assumption; run `dafny audit <proofRoot>/dfyconfig.toml` directly in CI if your project additionally forbids all Swift-level trust directives (`//@ extern`, `//@ assume`, `//@ assume_final`).
