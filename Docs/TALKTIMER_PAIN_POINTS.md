# Talk Timer case-study pain points

This register comes from the `talktimer-lemmaswift` port of the 17-action
`talktimer-lemmascript` state machine. The consumer repository contains expanded diagnostics,
consequences, and workarounds in `Docs/LEMMASWIFT_PAIN_POINTS.md`; this tool-facing copy keeps every
issue visible beside LemmaSwift's subset and roadmap.

| ID | Status / severity | Observed friction | Workaround or resolution in the case study |
|---|---:|---|---|
| LS-01 | Fixed 2026-08-23 | Verified enums, associated values, and exhaustive `switch` were unsupported, forcing an integer discriminant and one carrier containing every payload. | LemmaSwift now lowers payload-bearing cases to Dafny constructors and immutable switch bindings to match patterns; Talk Timer uses one 17-case associated-value `TalkTimerAction`. |
| LS-02 | Fixed 2026-08-30 | Every imperative `//@ pure` declaration initially emitted an empty logical function body and failed Dafny parsing with `invalid UnaryExpression`. | The logical body is now a generated delegation to a bodyless `<name>_pure` slot function: the file parses while the definition is pending, the rest of the module verifies, the open obligations are located errors, and `check`'s worklist names every pending slot. The definition is added below the slot's declaration in the additions-only proof file. |
| LS-03 | Intentional design | A contract that still needs proving lives on a companion lemma, so a function call does not automatically gain that unproved fact. | Prove and invoke the companion lemma explicitly; the case study does so for two tag helpers. |
| LS-04 | Fixed 2026-08-23 | A public custom initializer disqualified structural constructor lowering, while Swift's synthesized memberwise initializer is internal across targets. | LemmaSwift admits hand-written memberwise initializers only when complete initializer-set analysis proves that the field-label call has structural semantics; factories are no longer needed for cross-module construction. |
| LS-05 | Fixed 2026-08-24 | `helper(value, label: value)` failed specification parsing; omitting the label then failed semantic resolution as a missing Swift argument label. | Specification calls are positional: the resolver reads each argument's label from the Swift declaration, so specification-visible helpers keep idiomatic labels. |
| LS-06 | Fixed 2026-08-24 | Conditional `?:` expressions were rejected in both annotations and verified Swift bodies. | `condition ? a : b` now lowers in bodies and specifications alike, emitting Dafny's `if condition then a else b`. |
| LS-07 | Fixed 2026-08-26 at the declaration boundary | Generic `setAt<T>` / `removeAt<T>` helpers from LemmaScript were rejected. | LemmaSwift now admits standalone unconstrained generic verified free functions and emits Dafny `<T>` declarations; imperative pure helpers still need the existing LS-02 logical body, while calls and constraints remain deferred. |
| LS-08 | Fixed 2026-09-02 | Verified `String` was ASCII-only for sound Swift/Dafny equality and count semantics, so arbitrary user labels/tags had to be stored as UTF-8 `[UInt8]` with encoding validity as UI-boundary trust. | The text profile is named (`ascii-no-cr-1`), configurable (`textProfile`), header-stamped, and freshness-tracked; Stage 2 admits compiler-decoded literals and `isEmpty`/`+`/`hasPrefix`/`hasSuffix` on that domain. The `utf8Bytes` profile (`utf8-bytes-1`) retires the workaround: every `String` is admitted with no caller premise, and `.utf8.count`/`.unicodeScalars.count` claims are exact and proved additive; `==`, `.count`, affix queries, and String keys stay refused there because a scalar sequence does not decide them. |
| LS-09 | Partially fixed 2026-08-30 | No `Set`, `Dictionary`, generic collection algorithms, property-path mutation, or general array mutation in the subset. | Stage 1 admits `Set`/`Dictionary` over standard-library scalar elements and keys on Dafny's native `set`/`map`: literals, `contains`/`count`/`isEmpty`/`.keys`, optional subscript reads, and insert/remove/subscript-assign as value reassignment. Iteration, algorithms (closures), property-path and general array mutation remain open. |
| LS-10 | Fixed 2026-08-31 | Annotation errors sometimes had no Swift file/line; empty logical bodies were reported only at generated Dafny closing braces. | Every located diagnostic renders as `file:line:column: code: message` through one formatter, annotation-expression errors are pinpointed at the failing column inside the `//@` line, and pending logical bodies are a named worklist (LS-02). |
| LS-11 | Low | Expression lowering rejected a valid Swift `if` with partial returns followed by a shared fallback return. | Duplicate the fallback return so every branch returns explicitly. |
| LS-12 | Low | Dafny verified every obligation but one inferred-trigger warning still made `check` exit unsuccessfully under the default warning policy. | Add an explicit sequence-index trigger to the authored `forall`. |
| LS-13 | Medium | The mathematical integer profile does not establish Swift overflow freedom for timer and aggregate arithmetic. | Reporting-overflow checks at the wall-clock/parser boundary and an explicit remaining trust statement. |
| LS-14 | Low | This build emitted only the module `dfyconfig.toml`, while existing case-study audit scripts expect a generated root config. | Audit `Proofs/Core/dfyconfig.toml` directly; request a stable aggregate-config convention. |

## Highest-value tool improvements

1. ~~Generate parseable, declaration-named placeholders for intentional `function by method`
   logical slots.~~ Done — see Resolved: LS-02.
2. ~~Reconcile Swift argument labels with the specification call grammar.~~ Done — see
   Resolved: LS-05.
3. ~~Permit structural public initializers, or generate a verified/public constructor
   boundary.~~ Done — see Resolved: LS-04.
4. ~~Attach every annotation and proof-slot diagnostic to the owning Swift source span.~~
   Done — see Resolved: LS-10.
5. ~~Add conditional expressions~~ (done — see Resolved: LS-06); standalone unconstrained generic
   sequence-helper declarations are supported, while generic calls and constraints remain
   deferred — see Resolved: LS-07 and
   [DESIGN_GENERIC_FREE_FUNCTIONS.md](../DESIGN_GENERIC_FREE_FUNCTIONS.md).
6. Stabilize or document the generated proof-config layout used by audit automation.

## Successful stress result

Despite these issues, the case study verifies the complete reducer, practice-mode transitions,
import clamping, aggregations, replay preservation, and both replay round trips. Its final run
reports 5,045 verified obligations, zero errors, and no project assumptions, axioms, or trusted
declarations.

## Resolved: LS-10

LS-10 was fixed in two halves. The proof-slot half was LS-02's worklist and slot emission.
The location half was fixed on 2026-08-31: diagnostics carried full source spans through the
whole pipeline and lost them at rendering, where errors were joined as `code: message`. One
formatter, `CompilerDiagnostic.consoleDescription`, now renders every located diagnostic as
`file:line:column: code: message` — the compiler-standard prefix editors hyperlink — and a
diagnostic with no position renders without inventing one. Annotation-expression errors are
additionally pinpointed: the specification parser's byte offset within the argument, plus the
argument's offset within the line, re-anchor the comment's span at the exact failing column.
The format is a written contract shared with LemmaScript
([DIAGNOSTICS.md](DIAGNOSTICS.md)), whose extractor already records per-node lines.

## Resolved: LS-02

LS-02 was fixed in two halves. On 2026-08-28, `check` gained a pre-Dafny scan that reports
every unfilled slot as a worklist naming the function, proof line, and owning Swift source.
On 2026-08-30, the emission itself changed: a statement-shaped `//@ pure` implementation no
longer emits an empty logical body — its `function` body is a generated delegation to a
`<name>_pure` slot function, emitted bodyless — the generated text carries no comments, and
the worklist identifies slots as the generated file's bodyless declarations.

The pending state is now ordinary Dafny: the file parses, every other declaration in the
module verifies, and the open obligations — the by-method agreement and the `_ensures`
companion — are located errors at the slot's own declarations. Nothing is assumed anywhere:
an uninterpreted slot contributes no facts to other proofs, `dafny audit` stays clean, and
`check` cannot succeed while a slot is pending. The definition is supplied as pure addition —
the slot's body below its declaration, equivalence invariants inside the by-method loop — so
nothing generated is ever deleted, and the additions-only discipline is untouched. The five
`examples/` proofs are the migrated regression corpus; the same emission change can be
backported to LemmaScript, whose generated shape this follows.

## Resolved: LS-01

LS-01 was fixed on 2026-08-23 in both the translator and the originating case study. The frontend
records constructor signatures for reachable enum cases; resolution checks contextual and
qualified construction, labels, payload types, pattern arity, binding scope, uniqueness, and
exhaustiveness; Typed and Verification IR carry constructor parameters and match binders; and the
Dafny backend emits payload-bearing datatypes, constructor patterns, and validity predicates for
payload restrictions such as checked integers.

This fix covers Swift argument labels on constructors and patterns. LS-05 has since been resolved
on the positional side: the specification call grammar remains positional and the resolver reads
labels from the declaration, so a positional constructor is written in a contract expression.

The Talk Timer proof is the acceptance test: `TalkTimerAction` itself is a 17-case associated-value
enum, the universal payload carrier and separate `TalkTimerActionKind` no longer exist, and the
reducer binds each case's exact payloads in one exhaustive Swift `switch`. Dafny verifies the
resulting match with 5,045 obligations and zero errors.

## Resolved: LS-04

LS-04 was fixed on 2026-08-23. The refusal was keyed to the existence of any declared
initializer; it is now keyed to the complete set of initializers that can accept the call. The
frontend records each initializer body's self-assignment shape in the Raw IR, and resolution
admits structural construction only when every candidate for the memberwise-shaped call is
exactly the memberwise assignments — every stored property set once from the parameter labelled
after it, and nothing else. A struct can therefore declare the ordinary `public init` it needs
for cross-module construction and remain structurally constructible in verified code.

Everything else stays refused on its behavior: initializers that validate, transform, reorder,
or discard arguments, failable/throwing/generic initializers, and bodies with any non-assignment
statement. The analysis also accounts for omitted defaulted and variadic parameters: an extension
overload that can accept the field-label call remains a possible owner even when its complete
parameter list has additional labels. An extension initializer whose parameter shape cannot
accept that call does not suppress construction. Public factory functions remain valid style but
are no longer required.

## Resolved: LS-05

LS-05 was fixed on 2026-08-24, on the positional side of the fork. The specification dialect stays
byte-compatible with LemmaScript — no label syntax is added to the grammar — and the resolver
binds a specification call's arguments by position, taking each argument's label from the Swift
declaration. Position already binds arguments (Swift fixes argument order), so the label was
always a spelling check rather than what resolves the call; ambiguity cannot arise because two
callables with one base name are already refused (Dafny has no overloading). One rule covers all
three label sites — function calls, enum-case payloads, and memberwise construction — and applies
in every specification context, loop invariants included.

Body calls are unchanged: Swift requires the label there, and the resolver still does. A label
written inside a specification is no longer a dead-end `Expected ')'`; it is refused with a
diagnostic stating the rule and where the label comes from. The accepted trade, made deliberately:
a contract and its body spell the same call differently (`matches(x, x)` against
`matches(x, to: x)`), which is the price of keeping the dialect identical to LemmaScript's.

## Resolved: LS-06

LS-06 was fixed on 2026-08-24. `condition ? thenValue : elseValue` is one Parsed expression that
both surfaces reach: a Swift body lowers Swift's ternary from the folded syntax tree, and the
specification dialect folds `? :` between implication and disjunction — `p ==> a ? b : c` reads
the conditional as the consequent, `a || b ? c : d` reads the disjunction as the condition, and a
trailing conditional folds to the right, the grouping TypeScript gives the same text. The
condition must be Bool, the branches must agree on one type, and selection itself carries no
proof obligation: choosing between two already-checked values cannot trap.

Emission is Dafny's identical construct, `if condition then thenValue else elseValue`. In a
method, a branch that needs statement-form work (a call to a loop-bearing callable) becomes a
guarded temporary — the same shape as short-circuit `&&`/`||` — so only the taken branch's calls
execute, preserving Swift's evaluation order. The paired-implication workaround remains valid
style; it is no longer required.

## Resolved: LS-07

LS-07 was fixed on 2026-08-24 at the generic declaration boundary. LemmaSwift now carries an
unconstrained free function's ordered type parameters through Raw, Typed, and Verification IR and
emits the function and its companion lemma with native Dafny `<T>` parameters. Talk Timer can
therefore verify one `setAt<T>` and one `removeAt<T>` instead of specializing their proofs for every
action payload. Swift-source calls to generic verified helpers remain fail-closed until the
frontend carries compiler-resolved declaration identities.

The exact implemented/missing status is maintained in
[DESIGN_GENERIC_FREE_FUNCTIONS.md](../DESIGN_GENERIC_FREE_FUNCTIONS.md). The broader translation
design for calls, constraints, conformance evidence, and generic owners is in
[DESIGN_SWIFT_GENERICS.md](../DESIGN_SWIFT_GENERICS.md).

The admission is deliberately parametric. Every type parameter must occur in a value parameter;
constraints, parameter packs, `where` requirements, generic methods and initializers, generic
externs, explicit imports, and equality on an unconstrained type parameter remain refused. This
fix also does not change LS-02: the indexed-loop/append implementations are imperative `//@ pure`
functions, so each still needs one authored logical body in its additions-only proof file. Generic
support removes the per-element proof duplication; it does not synthesize that proof definition.

## Resolved: LS-02

LS-02 was fixed on 2026-08-28, on the diagnostic side the register proposed. The empty logical
slot of a `function ... by method` is intentional — its definition is the author's, written
between the braces in the additions-only proof file — but an unfilled slot is not parseable
Dafny, and Dafny discovered it as `invalid UnaryExpression` at a closing brace, one slot at a
time, naming nothing. `check` now scans every proof file before invoking Dafny and, when slots
are unfilled, fails with the whole worklist at once: each entry names the Dafny function, the
proof file and line to edit, and the owning Swift source. Once every slot is authored, the scan
steps aside and Dafny's own messages take over.

The generated-placeholder alternative was deliberately not taken: any auto-filled logical body
is a guess about what the implementation means, and a wrong guess would be verified. Detection
is by the printer's own shape — consecutive `{`, `}`, `by method {` lines, which the
additions-only invariant preserves verbatim until a definition is inserted — so the scan needs
no metadata, works on proofs generated by earlier tool versions, and cannot mistake a filled
body, an empty companion lemma, or a plain function for a slot.

## Clarified: LS-03 is intentional

LS-03 was initially registered as high-severity friction. That classification was incorrect. If a
contract is the theorem that still needs proving, it cannot also be placed on the function as an
already available interface fact. LemmaSwift's deterministic `<function>_ensures` companion is the
explicit proof boundary: downstream proofs invoke it when they need the established theorem. The
two explicit tag-helper invocations in Talk Timer are therefore expected proof structure, not an
enum follow-up or a tool defect to remove.
