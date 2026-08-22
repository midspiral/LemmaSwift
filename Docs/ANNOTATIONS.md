# Annotation reference

Annotations are `//@` comments. Where they may be written decides what they may talk about.

## On a declaration

| directive | argument | meaning |
|---|---|---|
| `//@ contract` | prose | what the declaration is for. Documentation; never proved. |
| `//@ verify` | — | prove this declaration. Without it, contracts are documentation. |
| `//@ pure` | — | declares freedom from effects. |
| `//@ extern` | — | trusted: the contract is taken as an axiom and nothing implements it here. |
| `//@ requires` | expression | a precondition callers must establish. |
| `//@ ensures` | expression | a postcondition this declaration promises. `\result` names the return value. |
| `//@ decreases` | integer expression | a measure that strictly decreases on every recursive call. |

## On a statement, inside a body

| directive | argument | meaning |
|---|---|---|
| `//@ invariant` | expression | holds before and after every iteration of the loop below. |
| `//@ decreases` | expression | a measure that strictly decreases, proving the loop below terminates. Optional: Dafny infers one for many loops. |
| `//@ assert` | expression | a claim the prover must discharge at this point. |
| `//@ assume` | expression | a claim taken on trust at this point. Emitted as an axiom. |

Statement directives attach to the statement immediately below them. A blank line breaks the
attachment, and an unattached `//@` comment is reported rather than ignored.

## Placement rules

A directive above a declaration and one at the top of its body are mutually exclusive — mixing
them is an error rather than a merge, so there is never a question of which set applies.

## The specification dialect

Contract expressions are not Swift. They read close to it, with these differences:

- ordinary integer arithmetic is mathematical in specifications, regardless of the module's
  executable integer model
- `==>` implies, `<==>` iff — both right-associative
- `\result` is the return value, and exists only in `ensures`
- `forall(i, body)` / `exists(i, body)` quantify over integers
- `nil` and `undefined` both mean absence
- decimal integer literals may use Swift-style separators, such as `100_000_000`
- `.length` and `.count` both mean size
- comparisons do not chain
- `&` and `<<` use the same fixed-width integer semantics as verified Swift expressions

At generation time, a top-level `&&` in `requires`, `ensures`, or `invariant` is emitted as
separate Dafny clauses in left-to-right order. A conjunction nested under implication,
quantification, disjunction, or negation remains part of that expression.
