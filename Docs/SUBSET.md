# The verified subset

What `lemmaswift check` can prove today, and what it refuses. For *why* each translation is sound —
and where Swift and Dafny disagree — see [SEMANTIC_TRANSLATION.md](SEMANTIC_TRANSLATION.md). Everything outside this list is
rejected with a source location and a reason — the toolchain never approximates.

## Declarations

| verified | not yet |
|---|---|
| free functions, static methods | initializers |
| instance methods on structs | anything on a class (reference identity) |
| computed properties (instance) | `mutating`, `async`, `throws` |
| protocol requirements marked `//@ extern` | generics |

A declaration is verified when it carries `//@ verify`. Without it a contract is documentation.

## Types

| verified | not yet |
|---|---|
| `Bool` | `Character` |
| `Int` (64-bit), `UInt8` | other widths, `Float`, `Double` |
| `[T]` for a verified `T` | `Dictionary`, `Set` |
| `T?` for a verified `T` | tuples, closures |
| structs whose stored properties are all verified types | enums, classes |
| `String`, **over ASCII only** — see below | |

### Integers carry their Swift bounds

Swift's fixed-width integers become Dafny's unbounded `int` plus a range predicate, and every
operation that traps in Swift routes through a checked function whose precondition *is* the
overflow obligation. A value of any type carries the bounds of every integer reachable inside it:
a sequence's length and elements, a struct's fields, and both together.

Division and remainder follow Swift, not Dafny. Dafny's `/` is Euclidean; Swift's truncates toward
zero, so `-7 / 2` is `-3` here and `-4` there. The emitted operators are built from magnitudes.

### Strings are ASCII-only, and say so

Dafny's `string` compares code units. Swift's `String` compares canonical equivalence and counts
grapheme clusters. Those agree **exactly on ASCII with carriage return excluded**, so every `String` parameter
carries an obligation that each character is ASCII and is not CR, which the caller must discharge.
CR has to go specifically: `"\r\n"` is one Swift `Character` and two Dafny `char`s while both
scalars are ASCII, so admitting it would make `s.count == |s|` false for a string the obligation
accepted. Under the restriction as stated, `.count` really is `|s|`. This is narrower than Swift, deliberately: the alternative
was a model that is quietly wrong on any non-ASCII text.

## Statements

| verified | not yet |
|---|---|
| `let` / `var` bindings, reassignment | `defer`, `switch`, labelled break/continue |
| `if` / `else if` / `else` | `repeat` |
| early `return`, `guard` | `throw`, `try` |
| `while`, with `//@ invariant` and `//@ decreases` | |
| `for x in a..<b`, `for x in a...b`, `for x in sequence` | `for` over anything else |

A `for` loop terminates by its range, so it takes no `//@ decreases`; writing one is an error
rather than being ignored. A closed range `a...b` carries an extra obligation that `a <= b`,
because Swift traps there while the lowered Dafny — `for i := a to b + 1` — would not.
In a `for x in sequence`, the index is generated and cannot be named in an invariant; walk
`0..<sequence.count` when the invariant needs to mention progress.

A body that reassigns a local or loops is emitted as a Dafny `method` rather than a `function`.
Only a `function` can be named in a contract, so such a declaration is verified but cannot be
called from another declaration's specification.

## Expressions

Arithmetic (`+ - * / %`, unary `-`), comparison, `&&`, `||`, `!`, calls to verified functions,
sequence `count`/`length` and subscripting, struct field reads, and instance dispatch.

Subscripting is checked: an out-of-range index is a proof obligation, matching Swift's trap.

## Contracts

Written in the specification dialect, not in Swift:

- `//@ requires`, `//@ ensures`, `\result`
- `==>` (implies) and `<==>` (iff), both right-associative
- `forall(binder, body)` and `exists(binder, body)` over integers
- `nil` and `undefined` both mean absence
- comparisons do not chain: `a == b < c` is rejected, `a == (b < c)` is not

## Trust

`//@ extern` marks a declaration as trusted: its contract is emitted as a Dafny axiom, so callers
must discharge its preconditions while nothing checks that the implementation honours what it
promises. Every generated proof lists its trusted declarations in its own header.

`//@ assume` is the other place a proof asserts without checking, and is emitted as
`assume {:axiom}` so the choice is explicit.
