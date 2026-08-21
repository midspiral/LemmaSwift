# Semantic translation

How Swift becomes Dafny, and why the result is a claim about the Swift program rather than about a
similar-looking one.

This is the document that matters. Everything else in the toolchain — extraction, the workspace,
the CLI — is plumbing around the decisions recorded here. If a translation rule below is wrong,
the tool reports "verified" for programs that crash.

---

## 1. First principles

Everything here follows from one claim the tool makes:

> **If the check passes, then whenever the function is called the way its contract promises, it
> will not crash, and it will return what it promised.**

Stated precisely, for a Swift function `f` and the Dafny `F` generated from it: if `dafny verify`
succeeds on `F`, then for every input satisfying `f`'s `//@ requires`, `f` does not trap — no
integer overflow, no out-of-range index, no division by zero — and its result satisfies every
`//@ ensures`.

The claim says nothing about inputs that break the preconditions, nothing about properties the
contract does not state, and nothing about the parts marked `//@ extern`, whose contracts are
assumed rather than proved.

Four principles are what that claim *requires*. Five more are how we avoid breaking them.

### What soundness requires

**1. Represent the value space faithfully, and mark its image.**
`Int → int` is an embedding, not an equality: Dafny holds values no Swift `Int` can. So the image
must be identified — `InInt64` says which `int`s are Swift `Int`s. Omit it and the prover reasons
over values the program cannot produce. Sequence lengths and struct fields each needed bounding
because each was a position where the image had gone unmarked.

**2. Simulate operations exactly on that image.**
Not approximately. `DivideInt64` equals Swift's `/` for every input in the image, which is why it
is rebuilt from magnitudes rather than spelled `/`. An operation that agrees on most inputs is a
different function.

**3. Every trap becomes an obligation, and the obligation is exactly the non-trapping condition.**
`AddInt64 requires InInt64(left + right)` is not a safety margin; it is precisely when Swift
proceeds rather than crashing. Too weak lets crashes through, too strong rejects correct programs.
The closed-range `5...4` case was this being too weak: Dafny's own check was `a <= b + 1`, and
Swift's condition is `a <= b`.

**4. Obligations must be total over the value.**
Every integer reachable inside a value must be constrained — through sequences, optionals, struct
fields, and every nesting of those. A partial obligation is worse than none, because it looks
complete. This is why every obligation is derived from one exhaustive traversal.

### How we keep them

**5. Refusal is a correct answer.** Floating point is cut not because it is hard but because
Dafny's `real` is an exact rational, so `0.1 + 0.2 == 0.3` would be provable and false. A refusal
costs a feature; a bad model costs the guarantee.

**6. State restrictions; never assume them.** ASCII-only strings are sound *because* the
restriction is a `requires` the caller discharges. The same narrowing left unstated would be a lie.

**7. Syntactic similarity is the primary hazard.** Every real defect found here was a construct
that looks identical in both languages — `==`, `/`, `count`, `int`, `<`. Constructs that look
different get noticed. Verify semantics, never spelling.

**8. Turn silent wrong answers into loud ones.** Exhaustive switches, byte-exact golden diffs, a CI
gate. A question that can be answered wrongly in silence eventually is.

**9. Record every assumption in the artifact.** `extern` and `assume` are the only constructs that
assert without checking; both are marked `{:axiom}` and listed in the proof's own header. An
invisible assumption is indistinguishable from a proved one.

### The test for a new rule

Principles 1–4 are checkable: **does the obligation discharged in Dafny imply the Swift property,
for every input?** If that cannot be answered, principle 5 applies.

### The rule they collapse to

> **Wherever Swift and Dafny disagree, the difference becomes a proof obligation or a refusal.
> It never becomes an approximation.**

Swift and Dafny look similar and are not the same language. `int` is unbounded in Dafny and 64-bit
in Swift. `/` is Euclidean in Dafny and truncating in Swift. `==` is structural on a Dafny datatype
and whatever the author wrote on a Swift struct. A translation that ignores any of these produces
Dafny that verifies while the Swift traps or returns something else.

Three ways a difference is handled, in order of preference:

1. **Encode it.** Emit Dafny that has Swift's behaviour — truncating division rebuilt from
   magnitudes, arithmetic routed through operators that carry Swift's trapping condition.
2. **State it as an obligation.** Emit the restriction as a `requires` the caller must discharge —
   integer ranges, ASCII strings, sequence lengths.
3. **Refuse.** Emit nothing and report a source location — floating point, `Character`, a struct
   with a hand-written `==`.

What is never done: emit something that looks right. Every refusal in the toolchain is a place
where option 1 and option 2 were both examined and neither was sound.

---

## 2. The pipeline

```
Swift source
  │  swift-syntax parses; comments are trivia
  ▼
Raw IR              declarations, preserved body syntax, //@ directives
  │  SemanticResolver — name resolution, typing, the verified subset
  ▼
Typed IR            every expression carries the type the resolver settled on
  │  VerificationLowerer — drops Swift-specific notions
  ▼
Verification IR     backend-neutral: no Swift, no Dafny
  │  DafnyBackend — the translation this document describes
  ▼
.dfy → dafny verify → verdict
```

Each arrow fails closed. A construct the next stage cannot represent stops there with a
`file:line:column` and a reason; nothing is dropped silently.

The resolver is the largest component (~3,500 lines) for one reason: **swift-syntax produces a
parse tree, not a typed AST**. Swift's own compiler computes the type information and does not
expose it, so the resolver re-derives it. Everything downstream depends on that being right.

---

## 3. Integers

Swift's `Int` is 64-bit and **traps** on overflow. Dafny's `int` is unbounded and never traps.
Translating `Int` to `int` alone would prove programs correct that crash in production.

### The model

A Swift integer becomes a Dafny `int` **plus a range predicate**:

```dafny
const Int64Min: int := -9223372036854775808
const Int64Max: int := 9223372036854775807

ghost predicate InInt64(value: int) { Int64Min <= value <= Int64Max }
```

Every parameter carries its range as a precondition, every result as a postcondition:

```dafny
function Rules_remaining(tally: Tally): int
  requires InInt64(tally.hits) && InInt64(tally.total)
  ensures InInt64(Rules_remaining(tally))
```

### Trapping operations become preconditions

Every operation that can trap is routed through a checked function whose **precondition is the
proof obligation**:

```dafny
function AddInt64(left: int, right: int): int
  requires InInt64(left + right)
{ left + right }
```

The caller must prove the sum is in range. That is exactly the condition under which Swift does not
trap, so proving the Dafny is proving the Swift does not crash.

This applies whether or not the IR marked the operation as needing a check. Swift traps
unconditionally; the flag records where the resolver *expected* a check, not where Swift performs
one, so it is not trusted.

### Division truncates, and Dafny's does not

`-7 / 2` is `-3` in Swift and `-4` in Dafny. They disagree whenever exactly one operand is
negative. Emitting `/` would be wrong on every such case:

```dafny
function DivideInt64(left: int, right: int): int
  requires right != 0
  requires InInt64(left) && InInt64(right)
  requires !(left == Int64Min && right == -1)
{
  var magnitude := AbsInt(left) / AbsInt(right);
  if (left < 0) != (right < 0) then -magnitude else magnitude
}
```

The quotient is built from magnitudes and the sign applied after. Remainder is defined from that
quotient, so its sign follows the dividend as Swift's does. A Dafny lemma pins all four sign
combinations. The two extra preconditions are Swift's other two traps: division by zero, and
`Int64Min / -1`, which has no representable result.

---

## 4. Obligations cross every type boundary

A range obligation is only sound if it reaches **every** integer inside a value. This is the rule
that has been broken most often, and each time the symptom was silence.

Obligations are derived from **one traversal**, so there is no second place to forget:

| type | obligation |
|---|---|
| `Int`, `UInt8` | `InInt64(x)` / `InUInt8(x)` |
| `[T]` | `InInt64(|s|)` — a Swift array's `count` is an `Int`, Dafny's `|s|` is an unbounded nat — **and** every element's obligation, under a quantifier |
| `T?` | the wrapped obligation, guarded by `x.Some?` |
| a struct | every field's obligation, reached through the field name |
| `String` | the length bound, and every character ASCII and not CR |

Nesting composes. A `[Row]` where `Row` has an `Int` field produces:

```dafny
requires InInt64(|rows|) && forall lemmaIndex0 :: 0 <= lemmaIndex0 < |rows| ==> InInt64(rows[lemmaIndex0].value)
```

Binders are numbered by depth. Sharing one name let an inner quantifier shadow an outer one, so
`[[Int]]` constrained `rows[i][i]` — the diagonal — and left every other element unbounded.

**The switch over types is exhaustive on purpose.** A new type form does not compile until it says
what bounds a value of it carries. That is the only mechanism preventing this class of bug from
recurring, and it has caught it three times.

---

## 5. Equality

Dafny compares datatypes, sequences and optionals **structurally**. Swift compares them with
whatever `Equatable` conformance the author wrote. Synthesised conformance is structural and models
exactly; a hand-written `==` can compare anything at all.

```swift
public struct Point: Equatable {
  public let x: Int
  public let tag: Int
  public static func == (lhs: Point, rhs: Point) -> Bool { lhs.x == rhs.x }   // ignores tag
}
```

Two points differing only in `tag` are **equal** in Swift and **different** in Dafny. Emitting
`a == b` would make `a == b ==> a.tag == b.tag` provable, and false in the program.

`==` is therefore permitted only where structural equality is faithful: primitives, ASCII strings,
and sequences, optionals and structs built from those — **provided no type in the chain declares
its own `==`**. The frontend records such a declaration as a static method, so this is decidable
rather than assumed. A refusal names the type that spoiled it.

---

## 6. Strings, and why they are ASCII-only

Dafny's `string` is a sequence of `char` compared by code units. Swift's `String` is a sequence of
**grapheme clusters** compared by **canonical equivalence**. These are different in three ways at
once: what a "character" is, what counts as equal, and what `count` returns.

They coincide on ASCII — **with carriage return excluded**:

```dafny
requires InInt64(|text|)
  && forall lemmaIndex0 :: 0 <= lemmaIndex0 < |text| ==> text[lemmaIndex0] as int < 128 && text[lemmaIndex0] as int != 13
```

CR has to go specifically. `"a\r\nb"` is **three** Swift `Character`s and **four** Dafny `char`s,
and every scalar is ASCII — so admitting it would make `s.count == |s|` false for a string the
obligation accepted. CRLF is the only ASCII grapheme cluster spanning two scalars, so excluding CR
is sufficient.

Under that restriction `.count` really is `|s|`, and `==` really is code-unit comparison. The
restriction is an obligation the caller discharges, not an assumption the emitter makes.

`Character` is refused: a grapheme cluster has no faithful Dafny value.

---

## 7. Sequences

`[T]` becomes `seq<T>`. Two things are not free:

**Length is bounded.** Swift's `count` is an `Int`; Dafny's `|s|` is an unbounded nat. Without the
bound, `values.count` cannot be shown to fit its own return type — Dafny reports exactly that.

**Indexing traps.** Swift traps on an out-of-range subscript, so indexing routes through a checked
helper and the bound becomes an obligation at every use:

```dafny
function SeqIndex<T>(elements: seq<T>, index: int): T
  requires 0 <= index < |elements|
{ elements[index] }
```

---

## 8. Structs

A struct becomes a Dafny datatype with one constructor; reading a stored property is that
constructor's destructor.

```dafny
datatype Tally = Tally(hits: int, total: int)
```

A Dafny datatype's fields are unbounded while a Swift struct's are not, so **the bounds cross the
type boundary explicitly** — see §4. Without that, arithmetic on a field cannot be shown to stay in
range, which is how the omission was found.

Instance methods have no Dafny counterpart, so a method is verified as a function of the value it
is called on, with the receiver as a leading `self` parameter. That is sound precisely because the
subset admits only immutable structs: there is no mutation for a receiver to observe.

---

## 9. Control flow

**Bodies are expressions where possible.** A Dafny `function` is an expression, so an early return
becomes nested `if/then/else`: `if c { return a }` followed by more statements is the same value as
`if c then a else <the rest>`, provided the taken branch really does return. `guard c else { ... }`
is `if !c { ... }` and is desugared in the parser.

**Reassignment and loops force a `method`.** That costs the declaration its callability from
contracts — only a `function` may be named in a specification — so a function is always preferred.
Proof steps do *not* force it: Dafny admits `assert` inside a function body.

**Loops.** A `for` becomes a Dafny counted loop. Two disagreements:

- A closed range `a...b` **traps in Swift** when `a > b`. Lowered as `for i := a to b + 1`, Dafny
  needs only `a <= b + 1`, which `5...4` satisfies — it verifies clean while the Swift crashes. The
  stricter bound is asserted. A half-open range needs nothing extra: Dafny's `for` already requires
  `lower <= upper`, which is Swift's condition exactly.
- Swift iterates a **snapshot**, so a sequence walk binds the sequence to a local before the loop.

---

## 10. Trust

Two constructs assert without checking. Both are recorded rather than hidden.

**`//@ extern`** marks a declaration whose contract is taken as an axiom:

```dafny
function {:axiom} Clock_tick(): int
  ensures InInt64(Clock_tick())
  ensures (Clock_tick() >= 0)
```

Callers must still discharge its preconditions. What is unchecked is whether the Swift
implementation honours what it promises. Every generated proof lists its trusted declarations in
its own header:

```dafny
// TRUSTED, NOT PROVED — contracts taken as axioms:
//   Clock.tick
```

**`//@ assume`** is emitted as `assume {:axiom}`. The attribute is what keeps it usable — the
workspace runs with warnings as errors — and what records that the author took the claim on trust.

---

## 11. A worked example

```swift
public struct Tally {
  public let hits: Int
  public let total: Int
}

//@ contract Remaining, given a well-formed tally.
//@ pure
//@ verify
//@ requires tally.hits >= 0
//@ requires tally.hits <= tally.total
//@ ensures \result >= 0
public static func remaining(tally: Tally) -> Int {
  return tally.total - tally.hits
}
```

becomes

```dafny
datatype Tally = Tally(hits: int, total: int)

function Rules_remaining(tally: Tally): int
  requires InInt64(tally.hits) && InInt64(tally.total)   // §4 — bounds cross the struct boundary
  requires (tally.hits >= 0)                             // the author's contract
  requires (tally.hits <= tally.total)
  ensures InInt64(Rules_remaining(tally))                // the result is a Swift Int
  ensures (Rules_remaining(tally) >= 0)                  // the author's contract
{
  SubtractInt64(tally.total, tally.hits)                 // §3 — subtraction can trap
}
```

Four of the six clauses were not written by the author. They are what makes the proof a statement
about the Swift program.

---

## 12. How these were found

Nearly every rule above exists because a proof attempt failed, not because anyone reasoned it out
in advance:

- Struct field bounds — Dafny rejected `tally.total - tally.hits` as possibly out of range.
- Sequence length bounds — Dafny rejected `values.count` as not fitting its return type.
- The CRLF hole in the string model — found while designing `Character`, by asking what
  `"\r\n".count` actually is.
- Structural equality — found while designing enums, by asking what `==` means on a datatype.
- Binder shadowing — found by testing `[[Int]]`, a nesting nothing had exercised.

The pattern is consistent: **the gaps are where two languages look the same.** They are not found
by reading the emitter, and they are not found by tests written against the emitter's own
assumptions. They are found by running a prover over real programs, and by asking what a Swift
construct actually does rather than what it appears to do.

That is the argument for the exhaustive switches, the golden diffs, and the CI gate: each one
turns a question that could be answered wrongly in silence into one that must be answered out loud.
