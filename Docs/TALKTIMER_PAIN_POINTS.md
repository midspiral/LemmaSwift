# Talk Timer case-study pain points

This register comes from the `talktimer-lemmaswift` port of the 17-action
`talktimer-lemmascript` state machine. The consumer repository contains expanded diagnostics,
consequences, and workarounds in `Docs/LEMMASWIFT_PAIN_POINTS.md`; this tool-facing copy keeps every
issue visible beside LemmaSwift's subset and roadmap.

| ID | Status / severity | Observed friction | Workaround or resolution in the case study |
|---|---:|---|---|
| LS-01 | Fixed 2026-08-23 | Payload-free verified enums and exhaustive `switch` were unsupported, forcing the reducer discriminant into an integer. | LemmaSwift now lowers enum cases to Dafny constructors and switches to checked matches; Talk Timer uses `TalkTimerActionKind` and an exhaustive 17-case switch. |
| LS-02 | High | Every imperative `//@ pure` declaration initially emitted an empty logical function body and failed Dafny parsing with `invalid UnaryExpression`. | Author logical sequence/update definitions in the additions-only proof file. |
| LS-03 | High | Swift postconditions were emitted on companion lemmas but were unavailable as modular facts at downstream logical function calls. | Repeat contracts on manual function definitions and explicitly invoke two tag-helper companion lemmas. |
| LS-04 | Medium | A public custom initializer disqualifies structural constructor lowering, while Swift's synthesized memberwise initializer is internal across targets. | Retain synthesized constructors and expose unverified public factories. |
| LS-05 | Medium | `helper(value, label: value)` failed specification parsing; omitting the label then failed semantic resolution as a missing Swift argument label. | Give specification-visible helpers `_` external parameter labels. |
| LS-06 | Medium | Conditional `?:` expressions were rejected in both annotations and verified Swift bodies. | Explicit returning branches plus paired implication postconditions. |
| LS-07 | Medium | Generic `setAt<T>` / `removeAt<T>` helpers from LemmaScript cannot be verified. | Specialize take, template, and replay-sequence helpers, multiplying annotations and logical slots. |
| LS-08 | Medium | Verified `String` is ASCII-only for sound Swift/Dafny equality and count semantics. | Store arbitrary user labels/tags as UTF-8 `[UInt8]`; treat encoding validity as UI-boundary trust. |
| LS-09 | Medium | No `Set`, `Dictionary`, generic collection algorithms, property-path mutation, or general array mutation in the subset. | Indexed local-append loops; unique display-key discovery remains in unverified UI code. |
| LS-10 | Medium | Annotation errors sometimes had no Swift file/line; empty logical bodies were reported only at generated Dafny closing braces. | Inspect recent annotations and generated `.dfy` declarations manually. |
| LS-11 | Low | Expression lowering rejected a valid Swift `if` with partial returns followed by a shared fallback return. | Duplicate the fallback return so every branch returns explicitly. |
| LS-12 | Low | Dafny verified every obligation but one inferred-trigger warning still made `check` exit unsuccessfully under the default warning policy. | Add an explicit sequence-index trigger to the authored `forall`. |
| LS-13 | Medium | The mathematical integer profile does not establish Swift overflow freedom for timer and aggregate arithmetic. | Reporting-overflow checks at the wall-clock/parser boundary and an explicit remaining trust statement. |
| LS-14 | Low | This build emitted only the module `dfyconfig.toml`, while existing case-study audit scripts expect a generated root config. | Audit `Proofs/Core/dfyconfig.toml` directly; request a stable aggregate-config convention. |

## Highest-value tool improvements

1. Extend the now-supported payload-free enums and exhaustive switches to associated-value cases
   and pattern bindings. The integer discriminant and invalid-action state space are already gone.
2. Make source contracts modular on pure logical functions without hand-copying them into `.dfy`.
3. Generate parseable, declaration-named placeholders for intentional `function by method`
   logical slots.
4. Reconcile Swift argument labels with the specification call grammar.
5. Permit structural public initializers, or generate a verified/public constructor boundary.
6. Attach every annotation and proof-slot diagnostic to the owning Swift source span.
7. Add conditional expressions and generic sequence helpers before broader collection support.
8. Stabilize or document the generated proof-config layout used by audit automation.

## Successful stress result

Despite these issues, the case study verifies the complete reducer, practice-mode transitions,
import clamping, aggregations, replay preservation, and both replay round trips. Its final run
reports 5,045 verified obligations, zero errors, and no project assumptions, axioms, or trusted
declarations.

## Resolved: LS-01

LS-01 was fixed on 2026-08-23 in both the translator and the originating case study. The frontend
now records reachable payload-free enum shapes and rejects raw/associated-value forms explicitly;
resolution supports contextual and qualified case construction and diagnoses non-enum,
unknown-case, duplicate-case, and non-exhaustive switches; Typed and Verification IR carry enum
constructors and matches; and the Dafny backend emits multi-constructor datatypes and `match`.

The Talk Timer proof is the acceptance test: its verified action discriminator is
`TalkTimerActionKind`, its reducer is a Swift `switch` over all 17 cases, and Dafny verifies the
resulting match with 5,045 obligations and zero errors. Associated-value enums remain a separately
documented subset boundary; they are not silently claimed as part of this fix.
