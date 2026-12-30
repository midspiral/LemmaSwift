# Annotation reference

Annotations are `//@` comments. Where they may be written decides what they may talk about.
This reference describes the current `tools/` frontend. The
[verified subset](SUBSET.md) lists the Swift types and operations available in
contracts and function bodies.

## On a declaration

| directive | argument | meaning |
|---|---|---|
| `//@ contract` | prose | what the declaration is for. Documentation; never proved. |
| `//@ verify` | — | prove this declaration (function, method, `init`/`init?`/`init!`, or computed property including `get throws` and optional unverified `set`). Without it, contracts are documentation. |
| `//@ pure` | — | keep the declaration logically callable. An imperative implementation becomes a Dafny `function by method`. |
| `//@ opaque` | — | requires `//@ pure` (incompatible with `//@ extern`). Emits `function {:opaque}` with `ensures` directly on the function and `reveal <name>();` inside `by method`, hiding the body from callers unless explicitly revealed in Dafny proofs (zero `dafny audit` findings). |
| `//@ extern` | — | emit a trusted `function {:axiom}` or `method {:axiom}` with its contracts (for non-mutating functions, properties, stored `static let`/`static var`, or `Error` `init`s) and skip body translation (visible to `dafny audit`). Mutually exclusive with `//@ verify`; when paired with `//@ pure`, `Never` returns and omitted unmodeled/defaulted parameters are disallowed. |
| `//@ extern opaque` | `opaque` / `opaque(equatable)` / `opaque(hashable)` | declare an audited uninterpreted Dafny value type (`type {:axiom}`) with `swiftc`-verified conformance probes and zero structural leakage (visible to `dafny audit`). |
| `//@ assume_final` | — | requires `//@ verify`. Opt-in brownfield escape hatch for a non-`final`, non-`private` instance method on a stateless (fieldless, `self`-free) non-`final` `class`. Verifies the base implementation and emits an explicit `lemma {:axiom} <name>_assume_final()` so `dafny audit` surfaces the non-override trust assumption (1 finding per method). |
| `//@ requires` | expression | a precondition callers must establish. |
| `//@ ensures` | expression | a postcondition this declaration promises. `\result` names the return value. |
| `//@ decreases` | integer expression | a measure that strictly decreases on every recursive call. |
| `//@ type` | `name int\|nat` | refine an `Int` parameter, result, or `let`/`var` local to Dafny `int` or `nat`. Use `\result` for the result. |

## On a statement, inside a body

| directive | argument | meaning |
|---|---|---|
| `//@ invariant` | expression | holds before and after every iteration of its `while` or `for` loop. |
| `//@ decreases` | expression | a measure that strictly decreases on a `while` loop, proving termination. Required on `while` loops (which lower to `while true { ... break }`); rejected on `for` loops (whose range supplies termination). |
| `//@ assert` | expression | a claim the prover must discharge at this point. |
| `//@ assume` | expression | a claim taken on trust at this point. Emitted as `assume {:axiom}`. |
| `//@ ghost let` / `//@ ghost var` | `name[: Type] = expression` | bind a proof-only local ghost variable (`ghost var` in Dafny), erased at Swift runtime. |
| `//@ ghost` | `name = expression` | update an existing proof-only ghost variable inside a loop or block. |

`assert`, `assume`, and `ghost` directives attach to the statement immediately below them (or at the
end of a block) and execute as proof steps at that point. A blank line breaks attachment, and an
unattached `//@` comment is reported rather than ignored.

## Placement and attachment

Declaration directives may be written immediately above the declaration or as the uninterrupted
annotation prefix at the start of its body, with two restrictions: `//@ extern` must be placed
immediately above the declaration (never in a body prefix), and nested local `func` declarations
reject all declaration annotations. When both placements are allowed and used, their clauses
compose in source order: declaration-leading clauses first, then body-prefix clauses. Duplicate
singleton directives and duplicate `type` targets remain errors.

`//@ extern` marks a trusted boundary declaration and is mutually exclusive with `//@ verify`
(combining them is an error; `//@ extern` selects the declaration on its own and may be paired with
`//@ pure`, `//@ requires`, and `//@ ensures`). LemmaSwift emits a Dafny `{:axiom}` signature without
translating its Swift body, so callers can verify against its contract while `dafny audit` flags the
assumption.

`//@ assume_final` is an opt-in brownfield boundary for comments-only verification of upstream Swift
classes that cannot be marked `final`. By default, LemmaSwift requires `final` (on the class or method)
or `private` for verified stateless `class` instance methods so subclasses cannot silently override the
verified implementation (`private` `self`-free methods are admitted even on stateful non-generic
classes). Adding `//@ assume_final` alongside `//@ verify` on a non-`final`,
non-`private` stateless `class` instance method keeps all statelessness checks intact (no non-static
stored or observer properties, no `self` reference) and emits a `lemma {:axiom} <name>_assume_final()`
marker so `dafny audit` records the non-override assumption explicitly. Placing `//@ assume_final` on
an already-`final`/`private` method, a stateful class, a `static` method, or a non-class declaration
is an error.

Loop `invariant` clauses work immediately before a `while` or `for` loop, at the uninterrupted start
of its braced body, or split across both placements (invariants compose). Loop `decreases` clauses
work the same way on `while` loops (writing two decreases measures for one loop is an error), and
are rejected on `for` loops because the loop range supplies termination.

At an exact nested-construct boundary, the enclosing construct owns its body-prefix annotations.
This is LemmaScript's rule and removes the otherwise unavoidable ambiguity:

```swift
while outer < limit {
  //@ invariant outer <= limit
  while inner < limit {
    //@ invariant inner <= limit
    inner = inner + 1
  }
}
```

The same rule makes `decreases` at the beginning of a function apply to recursive calls even when
the first statement is a loop. Put that loop's measure at the start of the loop body. Away from
such an overlap, before-construct and body-prefix placement mean the same thing.

## Integer refinements

`Int` uses the selected integer model: `swiftChecked` by default for both
unconfigured files and configured modules (or `mathematical` when explicitly set
in `lemmaswift.toml`). A declaration-wide refinement changes the Dafny binding:

```swift
//@ type start nat
//@ type \result nat
```

`nat` adds a nonnegative-integer refinement; `int` follows the selected integer
model (`SwiftInt` in checked mode, unbounded `int` in mathematical mode).
Targets may be parameters, uniquely named initialized `let`/`var` local bindings in functions/methods/initializers, or `\result` (computed properties only allow `\result`; uninitialized or shadowed locals cannot be refined).
A target must exist and must have Swift type `Int`; misspelled, duplicate, or non-`Int` targets are
errors, never ignored. The refinement does not change Swift's runtime type.

## The specification dialect

Contract expressions are not Swift. They read close to it, with these differences:

- ordinary integer arithmetic is mathematical in specifications, regardless of the module's
  executable integer model
- `==>` implies, `<==>` iff — both right-associative
- `\result` is the return value, and exists only in `ensures`
- `\old(expr)` evaluates `expr` against the pre-state `self` and initial function parameters (not locals or ghosts) in `ensures` clauses and body proofs of `mutating` methods
- `\index` refers to the zero-based iteration count inside `for` loops (sequence `for x in seq`, range `lo..<hi`/`lo...hi`/`range.reversed()`, and `zip(...)`) in `//@ invariant`, `//@ assert`, `//@ assume`, and `//@ ghost` clauses
- `forall(i, body)` / `exists(i, body)` quantify over `int` by default
- `forall(i: nat, body)` / `exists(i: int, body)` use an explicit shared binder type
- `==` and `!=` are the equality operators (`===` and `!==` are not accepted in specifications)
- `nil` means absence (`undefined` is not accepted; an identifier named `undefined` refers to a normal Swift binding)
- decimal integer literals may use Swift-style separators, such as `100_000_000`
- string literals are ordinary single-line `"..."` forms; the escape subset `\n`, `\r`, `\t`,
  `\"`, `\\`, and `\u{...}` is decoded exactly as Swift's compiler decodes it. Under
  `textProfile = "asciiNoCR"`, the decoded value must be ASCII without `\r` (so `"\u{E9}"` and
  `"\r"` are refused); under `textProfile = "opaque"`, arbitrary Unicode literals are accepted and
  NFC-normalized at translation time. Swift's raw `#"..."#` delimiters, multiline `"""` forms, and
  `\(...)` interpolation are not accepted in a specification (in Swift bodies, safe interpolation is
  only admitted inside ignored `//@ extern` diagnostic arguments and `assert`/`precondition`/`fatalError` messages)
- `.length` is rewritten to `.count` for supported collections (`Array`, `Set`, `Dictionary`) and
  `asciiNoCR` `String` values
- `perm(a, b)` states that two arrays are multiset permutations (`multiset(a) == multiset(b)`)
- calls inside specifications may target selected `//@ pure` free functions, instance/`static`
  methods, verified computed properties, struct/enum constructors, and pure inline collection
  combinators (`map`, `compactMap`, `filter`, `allSatisfy`, `contains(where:)`, `first(where:)`,
  `firstIndex(where:)`, `lastIndex(where:)`, `zip(a, b).map`, and `Dictionary.merging(_:uniquingKeysWith:)`);
  both labeled and unlabeled Swift arguments are supported
- an exhaustive `switch` can be the complete specification expression. It shares statement-switch
  lowering and supports enum/`Optional`/`Result` cases (including grouped patterns like `case .a, .b:`,
  multi-case matching payload bindings, and single-level nested single-payload patterns like
  `case .outer(.inner(let v)):`), tuple switches (`switch (a, b)`), integer range patterns,
  `static let`/`UInt8(ascii:)`/verified pure static property patterns, `Equatable` struct and
  `opaque(equatable)` switches, `case let x:`, and scalar literal cases (`Int`, `Bool`, `Character`,
  `String`, plus `default`); each arm contains one expression
- for Swift 6 typed-throwing functions/computed properties (`throws(E)`) and untyped throwing
  functions/computed properties (`throws`), `\result` in `//@ ensures` has type `Result<T, E>` or
  `Result<T, any Swift.Error>` (so postconditions can match
  `switch \result { case .success(let v): ...; case .failure(let e): ... }` or compare
  `\result == .success(...)` / `.failure(...)` when `T` and `E` are `Equatable`)
- `condition ? thenValue : elseValue` selects one of two values; it binds tighter than `==>` and
  looser than `||`, and a trailing conditional folds to the right
- comparisons do not chain

Parser recognition alone does not make an operation verifiable: consult [SUBSET.md](SUBSET.md) for
the exact supported types, operators, and refusal boundaries.

For example, this postcondition states both the selected case and the value of its payload:

```swift
enum Lookup { case found(Int); case missing }

//@ verify
//@ ensures switch input { case .found(let value): \result == value; case .missing: \result == 0 }
func value(_ input: Lookup) -> Int {
  switch input {
  case .found(let value): return value
  case .missing: return 0
  }
}
```

The switch is the whole proof expression because Swift permits switch expressions only directly
as a return, throw, or assignment source. Use multiple contract clauses when another independent
fact is needed. `where` clauses, multi-level nested non-tuple patterns, and
non-exhaustive matches remain outside the specification subset.

Use separate `//@ requires`, `//@ ensures`, or `//@ invariant` lines when you
want separate proof clauses. A conjunction written in one expression stays in
that expression.
