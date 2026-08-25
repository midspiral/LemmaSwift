# Problem: argument labels in contracts (LS-05)

Change against `midspiral/LemmaSwift`. Scratch file — delete before the PR.

---

## Context

A contract can call a verified helper, so a spec reads like the program it describes:

```swift
//@ pure
//@ verify
//@ ensures matches(x, to: x)          // calls the helper below
public func reflexive(_ x: Int) -> Bool { return matches(x, to: x) }

public func matches(_ a: Int, to b: Int) -> Bool { return a == b }
```

The body call `matches(x, to: x)` works. The identical text in the `//@ ensures` does not.

## First principle

> A call means the same thing wherever it is written. If `matches(x, to: x)` is how the body
> names that function, the contract must be able to name it the same way — same spelling, same
> meaning — or the contract is describing a different call than the program makes.

So a contract call and a body call to the same function must accept the **same argument syntax**,
including Swift's labels.

## Ground truth — what each layer does today (reproduced with the built binary)

| # | the call, in a contract | who rejects it | why |
|---|---|---|---|
| A | `matches(x, to: x)` — with the label | **spec parser** → `annotation.invalid-expression` | its call grammar reads bare expressions; `to:` has no rule |
| B | `matches(x, x)` — label dropped | **resolver** → `semantic.call.argument-label` | it checks the call against the callee, whose parameter's external label is `to` → "Missing argument label" |
| C | helper redeclared `matches(_:_:)` | nobody → **verified** | no labels to reconcile, so both layers agree |

The same three states in the body verify at A and fail at B/C's mirror — the body path already
accepts labels. Only the contract path is caught.

## The pincer

Two layers pull opposite directions, and the author is between them:

- The **spec parser** (`Annotations/SpecificationPostfixForms.swift`, `parseCallArguments`) cannot
  *produce* a label: it appends one bare expression per comma.
- `fromSpecification` stamps every contract-call argument `label: nil`
  (`Semantics/.../ContractResolver.swift`, moving to `IR/Raw/ParsedBody.swift` under the body-
  lowering change).
- The **resolver** (`ExpressionResolver.swift`, `guard argument.label == parameter.externalName`)
  runs the *same* label check for body and contract calls. Bodies carry real labels and pass;
  contract calls carry `nil` and fail against any labeled callee.

The resolver is not wrong — it enforces Swift's labels everywhere, correctly. The spec parser
simply never hands it a label to check. **One layer demands what the other cannot supply.** The
only escape is C: strip the helper's labels, which is unidiomatic Swift and the pain point's
complaint.

## Why this is fixable cleanly (unlike the `&` case)

Some dialect divergences are genuine conflicts — Swift and TypeScript disagree on `&` precedence,
so one side must lose. **Labels are not that.** LemmaScript is positional and has no labels to
contradict Swift's; the spec parser just needs to *accept* a label, and the resolver *already*
knows how to check one. The fix adds capability; it removes nothing. Positional contract calls keep
parsing, so the shared LemmaScript corpus is untouched — this is a Swift-ward extension of the
dialect, not a break.

## DECISION: Fix B was chosen and implemented instead

The section below records the original Fix A proposal. After review, the fix landed on the
positional side: the grammar stays identical to LemmaScript, and the resolver binds
specification arguments by position, reading labels from the declaration. Rationale: no
ambiguity is possible (one callable per base name — Dafny has no overloading), the label never
resolved anything (position does), and dialect identity with LemmaScript was judged the more
valuable consistency. Trade accepted: contract and body spell the same call differently.

## (superseded) Fix A — let a contract call carry the label

Teach the specification call grammar to read `label: value`, carry the label to the resolver, and
let the existing check do its job. No resolver change: it enforces labels correctly today and has
only ever been starved of them.

## Implementation, in plain English

1. **Spec parser reads the label.** In `parseCallArguments`, before parsing each argument, look
   ahead for `identifier` followed by `:`. If present, consume both and record the identifier as
   that argument's label; otherwise the label is absent. (`forall`/`exists` keep their own rule —
   their binder `:` is a type, parsed before this path, so nothing there changes.)

2. **The call node carries the labels.** Add `argumentLabels: [String?]` to
   `SpecificationExpression`, parallel to the call's argument children, one entry per argument.
   Absent label = `nil`. Additive with a default, so every other node and the emitted JSON are
   unchanged.

3. **`fromSpecification` threads the label through.** In its `.call` arm, pair each argument child
   with its recorded label and build `ParsedArgument(label:value:)` instead of hardcoding
   `label: nil`.

4. **Resolver — nothing.** `guard argument.label == parameter.externalName` now receives the real
   label and passes exactly as the body path does. This is the point: the check was always right.

5. **Reject the malformed shapes the same way Swift does.** A label with no callee parameter, a
   missing required label, or a wrong label already produce `semantic.call.argument-label` from the
   resolver — that path now simply gets exercised from contracts too. Confirm the diagnostics read
   sensibly; no new code.

## Flow — one call, one grammar

```
contract text  ── spec parser ──▶  reads `label: value`  ──▶  fromSpecification  ──▶  ParsedArgument(label,value)
                                                                                           │
body text      ── SwiftSyntax ──▶  reads `label: value`  ──▶  (already) ────────────▶  ParsedArgument(label,value)
                                                                                           ▼
                                                              resolver: argument.label == parameter.externalName
```

Both paths now hand the resolver the same shape. Today the top path drops the label at the parser
and again at `fromSpecification`; the fix removes both drops.

## Verification

1. **The pincer opens, both jaws** — new tests: state A (`matches(x, to: x)`) verifies; state B
   (`matches(x, x)` against a labeled callee) still refuses with `semantic.call.argument-label`;
   a *wrong* label (`matches(x, from: x)`) refuses; `_:_:` helpers (state C) still verify.
   These are contract-side mirrors of the body-call label tests that already exist.
2. **No regression** — `./scripts/swift-toolchain-test.sh`, `./scripts/lemmaswift-check.sh`, and
   the shared spec conformance corpus (`examples/Comparison`) all green; committed proofs
   regenerate byte-identical.
3. **The pain point, gone in real code** — a helper keeps its idiomatic Swift labels and is called
   with them from a contract, verifying without the `_:_:` workaround.

## Docs (GEN.md gate)

`Docs/ANNOTATIONS.md` (the contract-call grammar) and `Docs/SUBSET.md` if it states the positional
restriction. `Docs/TALKTIMER_PAIN_POINTS.md` LS-05 → Fixed. Note in the PR that the spec dialect now
*accepts* Swift labels LemmaScript's grammar would not — a deliberate, additive, Swift-ward
divergence, and Nada's call as the dialect owner.
