# Annotation reference

Annotations are `//@` comments. Where they may be written decides what they may talk about.
This reference describes the current `tools/` frontend. The
[verified subset](SUBSET.md) lists the Swift types and operations available in
contracts and function bodies.

## On a declaration

| directive | argument | meaning |
|---|---|---|
| `//@ contract` | prose | what the declaration is for. Documentation; never proved. |
| `//@ verify` | — | prove this declaration. Without it, contracts are documentation. |
| `//@ pure` | — | keep the declaration logically callable. An imperative implementation becomes a Dafny `function by method`. |
| `//@ requires` | expression | a precondition callers must establish. |
| `//@ ensures` | expression | a postcondition this declaration promises. `\result` names the return value. |
| `//@ decreases` | integer expression | a measure that strictly decreases on every recursive call. |
| `//@ type` | `name int\|nat` | refine an `Int` parameter, result, or `let`/`var` local to Dafny `int` or `nat`. Use `\result` for the result. |

## On a statement, inside a body

| directive | argument | meaning |
|---|---|---|
| `//@ invariant` | expression | holds before and after every iteration of its loop. |
| `//@ decreases` | expression | a measure that strictly decreases, proving its `while` loop terminates. Optional: Dafny infers one for many loops. |
| `//@ assert` | expression | a claim the prover must discharge at this point. |
| `//@ assume` | expression | a claim taken on trust at this point. Emitted as an axiom. |

`assert` and `assume` attach to the statement immediately below them and execute as proof steps
before it. A blank line breaks attachment, and an unattached `//@` comment is reported rather than
ignored.

## Placement and attachment

Declaration directives may be written immediately above the declaration or as the uninterrupted
annotation prefix at the start of its body. Both placements are permanent input forms. If both are
used, their clauses compose in source order: declaration-leading clauses first, then body-prefix
clauses. Duplicate singleton directives and duplicate `type` targets remain errors.

The annotation reader also recognizes `//@ extern` above bodyless protocol
requirements, but the current frontend does not translate trusted calls through
them. It is not a supported verification directive for callable code.

Loop `invariant` and `decreases` clauses likewise work immediately before a `while`, at the
uninterrupted start of its braced body, or split across both placements. Invariants compose;
writing two decreases measures for one loop is an error. `for` loops are not
supported by the current translator, even though the reader can attach annotations to them.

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

`Int` uses the selected integer model: `swiftChecked` for an unconfigured file,
or the configured module's model (`mathematical` by default). A declaration-wide
refinement changes the Dafny binding:

```swift
//@ type start nat
//@ type \result nat
```

`nat` adds a nonnegative-integer refinement; `int` follows the selected integer
model (`SwiftInt` in checked mode, unbounded `int` in mathematical mode).
Targets may be parameters, `let`/`var` local bindings anywhere in the declaration, or `\result`.
A target must exist and must have Swift type `Int`; misspelled, duplicate, or non-`Int` targets are
errors, never ignored. The refinement does not change Swift's runtime type.

## The specification dialect

Contract expressions are not Swift. They read close to it, with these differences:

- ordinary integer arithmetic is mathematical in specifications, regardless of the module's
  executable integer model
- `==>` implies, `<==>` iff — both right-associative
- `\result` is the return value, and exists only in `ensures`
- `forall(i, body)` / `exists(i, body)` quantify over `int` by default
- `forall(i: nat, body)` / `exists(i: int, body)` use an explicit shared binder type
- `===` and `!==` are the shared equality spellings; `==` and `!=` are accepted aliases and
  normalize to the same syntax tree
- `nil` and `undefined` both mean absence
- decimal integer literals may use Swift-style separators, such as `100_000_000`
- string literals are ordinary single-line `"..."` forms; the escape subset `\n`, `\r`, `\t`,
  `\"`, `\\`, and `\u{...}` is decoded exactly as Swift's compiler decodes it, and the decoded
  value must lie in the current `asciiNoCR` domain (so `"\u{E9}"` and `"\r"` are refused).
  Swift's raw `#"..."#` delimiters, multiline `"""` forms, and `\(...)` interpolation
  are not accepted in a specification; interpolation is also unsupported in bodies
- `.length` is rewritten to `.count`; only supported array counts are modeled,
  not arbitrary members or String counts
- User-defined free-function calls use positional arguments and must target selected `//@ pure` free
  functions with unlabeled Swift parameters, such as `_ value: Int`.
  Written argument labels are refused. Struct/enum construction likewise needs
  a supported Swift initializer/case with unlabeled arguments; the rewrite
  does not supply missing labels. Enum patterns retain their Swift payload labels
- an exhaustive `switch` can be the complete specification expression. It tests cases and binds
  associated values without exposing a payload outside the case that owns it; each arm contains
  one expression and uses the supported statement-switch patterns
- `condition ? thenValue : elseValue` selects one of two values; it binds tighter than `==>` and
  looser than `||`, and a trailing conditional folds to the right
- comparisons do not chain

Parser recognition alone does not make an operation verifiable: `UInt8`,
bitwise operators, and shifts are outside the current type/operation subset.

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
fact is needed. `where`, grouped/nested/literal patterns, and non-exhaustive matches remain outside
the specification subset.

Use separate `//@ requires`, `//@ ensures`, or `//@ invariant` lines when you
want separate proof clauses. A conjunction written in one expression stays in
that expression.
