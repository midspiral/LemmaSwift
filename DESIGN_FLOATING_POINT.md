# Idealized-real verification for Swift Float and Double

Status: proposed, revised October 30, 2026. This document enables no source
forms and changes no dependency pins. The current [subset](Docs/SUBSET.md)
rejects floating-point types. Implementation references target the `tools/`
verifier at `89a9c28474e29386839c6dc6474473bfe8d363a3`.

## 1. Decision and motivation

Start with an explicit, opt-in **idealized-real model** for scalar Swift `Float`
and `Double`. Translate admitted calculations into Dafny `real` arithmetic to
verify their mathematical algorithms. Keep `Float` and `Double` distinct in
compiler binding and the source IR, although both have the same real-valued
interpretation in this model.

Use the existing Dafny 4.11.0 pin, which already provides
[mathematical real numbers](https://dafny.org/v4.11.0/DafnyRef/DafnyRef#sec-numeric-types).
No native floating-point backend or IEEE implementation is a prerequisite.
Faithful IEEE semantics and numerical-error bounds are separate future designs.

The motivating [RE-USE Apple inference library](https://github.com/quangng2000/reuse-apple/tree/c3dbe9e6cf1a8ed054e7a7f65d08a5dccd35306f)
uses floating samples and numerical kernels. Real arithmetic can support
algorithmic bounds and relationships around scalar processing. It does not
establish the accuracy or behavior of its Swift, MLX, or Metal implementation.
Existing integer frame-accounting proofs remain independent of this work.

## 2. What a successful proof means

Given the author's preconditions, the **idealized program** satisfies its
contracts and the model's well-definedness obligations. Floating parameters
range over mathematical reals; admitted operations use exact real arithmetic.
The model imposes no binary32/binary64 precision or magnitude bound.

This is an alternate mathematical semantics, not an overapproximation that
covers all IEEE executions. A successful proof does not establish floating
rounding behavior, overflow/underflow, NaN/infinity behavior, numerical error,
or agreement with the executed Swift program. It also does not establish
runtime branch choices or termination when rounding changes control flow.
Any checked-integer obligations in a mixed function are proved along this
idealized execution; they do not independently certify the actual Swift path.

For example:

```swift
let x: Float = 16_777_216
let answer = (x + 1) - x
```

The real model gives `1`; Swift `Float` gives `0`. The analogous `Double`
example uses `9_007_199_254_740_992`. Local Swift 6.1.2 probes confirmed both
results. All operands and results in these examples are finite: requiring
finite inputs does not make exact-real arithmetic a faithful IEEE model.

Proof output must say **"verified under idealized-real semantics"** wherever
such a module's verification result is reported. It must not advertise an
unqualified floating-point safety or numerical-correctness guarantee.
The same qualification applies to functions that call these functions.

## 3. Small scalar acceptance boundary

Admit only ordinary non-generic verified free functions, with scalar floating
parameters, results, locals, and existing Boolean/control-flow constructs.
Each implementation stage enables only its listed operations:

- Compiler-identified `Swift.Float` and `Swift.Double`, never a similarly named
  local type. SourceKit must identify the selected operators and bindings.
- Decimal literals, copying, scalar comparisons, and Boolean combinations.
- Unary negation and `+`, `-`, `*` in the arithmetic stage.
- `/` in a later stage with a nonzero-denominator obligation.
- Calls between selected functions using the same model, retaining the current
  contract and termination requirements.

Initially reject conversions between floating formats or to/from integers,
mixed-format operations, generic floating constraints, floating arrays,
optionals and stored nominals, higher-order callbacks, and pure-function slots.
Existing non-floating features retain their current admission rules.

Reject `isFinite`, `isNaN`, infinities, NaN constructors, `sign`, `bitPattern`,
format-specific constants and rounding APIs, remainders, `addingProduct`, square
root, transcendental functions, and external numerical kernels. Do not replace
classification checks with constants such as `isFinite == true`: their Swift
meaning is outside this model. Later admissions need an explicit interpretation.

Mapping both formats to `real` must not erase source distinctions before
binding, permit an invalid source call, or create an implicit conversion.
Container/equality eligibility must remain separate from scalar type admission.

## 4. Literal, operation, and contract semantics

**Literals:** interpret the admitted decimal source spelling as an exact
rational, including integer-form literals contextually typed as `Float` or
`Double`. For example, `0.1` means exactly `1 / 10`, not the binary floating
value Swift rounds it to. Parse decimal digits directly; never pass through
host `Float` or `Double`. Emit real-typed constants even for integer-like
spellings so a floating `1 / 2` cannot become Dafny integer division.
The first grammar can accept digits, underscores, an optional decimal point,
and unary sign; reject hexadecimal/exponent spellings until separately
implemented. The original Swift source must still typecheck. An integer-typed
literal stays in the selected integer model.

**Arithmetic:** use exact real `+`, `-`, `*`, `/`, and unary negation. There is
no rounding after an operation and no finite-range overflow obligation.
Positive and negative zero both denote real zero. Comparisons and equality
use real ordering/equality, including reflexivity. These are model choices,
not claims about Swift special values.

**Division:** require a proof that the denominator is nonzero whenever the
division is evaluated. This is a real-model well-definedness condition, not
an assertion that Swift floating division by zero traps. Keep the obligation
conditional on the actual modeled branch or short-circuit path. An unguarded
division with no sufficient precondition must fail verification.

**Contracts:** floating expressions in `requires`, `ensures`, assertions, and
invariants use the same exact-real semantics as the translated body, including
well-definedness checks on division. Preserve type information through temporary
specification helpers so floating division never reaches the current integer
truncation helpers. Retain the current integer body/specification rules under
`integerModel`; the new setting is independent. Do not mix idealized and future
IEEE function summaries silently.

Nonlinear multiplication and division may require proof hints or time out.
Translation support does not promise automatic proof of every real identity.
Solver failures and timeouts must never be reported as verified results.

## 5. Configuration, implementation, and proof identity

Proposed module setting:

```toml
floatingPointModel = "idealizedReal"
```

The default is `"disabled"`, independently of `integerModel`. **Neither value
nor this key is implemented today; the current parser rejects the key.**
Initially require configured modules so an unconfigured invocation cannot
silently opt in. Model settings must apply consistently across a selected call
graph; a call across incompatible models must be rejected.

Implement within the current pipeline:

- [types.swift](tools/src/types.swift) and [ir.swift](tools/src/ir.swift): retain
  distinct source floating types, exact decimal constants, and typed real
  operations; prevent automatic admission of floating containers.
- [sourcekit.swift](tools/src/sourcekit.swift), [expressions.swift](tools/src/expressions.swift),
  and [resolve.swift](tools/src/resolve.swift): bind source primitives, translate
  admitted literals/operations, and refuse unmodeled APIs and conversions.
- [transform.swift](tools/src/transform.swift) and [dafny.swift](tools/src/dafny.swift):
  lower both bodies and contracts to `real`, with path-sensitive denominator
  obligations. Preserve integer lowering and source control-flow structure.
- [config.swift](tools/src/config.swift) and [workspace.swift](tools/src/workspace.swift):
  gate admission, label results, and record model identity in proof freshness.

Use a versioned identity such as `swift-idealized-real-v1`. Record the model,
literal policy, admitted operations, translator version, source/compiler
context, and Dafny/solver versions in manifests and generated proof headers.
Model changes must invalidate freshness. Authored proof additions must remain
preserved; old IEEE-oriented or unlabeled artifacts cannot count as fresh
idealized-real proofs. Display the qualification for checked results and
exported proof artifacts, not just in the configuration file.

## 6. Examples and validation

This is a **future acceptance example**, interpreted under the explicitly
selected real model; today's LemmaSwift still rejects its floating types:

```swift
//@ verify
//@ ensures \result >= -1.0 && \result <= 1.0
func clampSample(_ value: Float) -> Float {
  if value < -1.0 { return -1.0 }
  if value > 1.0 { return 1.0 }
  return value
}
```

Its simplified mathematical Dafny counterpart is:

```dafny
method ClampSample(value: real) returns (result: real)
  ensures -1.0 <= result <= 1.0
{
  if value < -1.0 { result := -1.0; }
  else if value > 1.0 { result := 1.0; }
  else { result := value; }
}
```

An arithmetic-stage example can prove `(x + y) - y == x` in the real model.
That property is intentionally not a general IEEE execution guarantee.

Each stage needs positive proofs, false-contract rejections, and refusal tests:

- Exercise both source formats, literal precision, decimal/integer contextual
  typing, signed zero collapse, compiler-selected identities, and overload
  rejection. Validate arithmetic against exact rational expectations.
- Check body and specification lowering together and separately; ensure the
  integer and real division paths remain distinct. Division tests must cover
  zero, insufficient preconditions, and unreachable short-circuit operands.
- Verify model opt-in, default refusal, call consistency, result labels, and
  freshness invalidation. Do not hide assumed contracts or weaken assertions.
- Retain explicit Swift/real disagreement examples, including the rounding
  counterexamples above. These test the scope disclosure, not correspondence.
- Run existing regression gates and record solver timeouts honestly. Native
  Swift agreement on selected exact cases is useful but cannot validate the
  model as IEEE semantics.

## 7. Delivery in separate small PRs

1. **Scalar real model:** opt-in/configuration and proof labels, distinct
   source Float/Double types, exact decimal literals (including signed
   literals), copying, comparisons, and simple existing control flow. Prove
   the clamp example for both formats. Reject general arithmetic at this step.
2. **Basic arithmetic:** unary negation and `+`, `-`, `*`, including matching
   specification lowering, positive proofs, and false-contract tests.
3. **Division:** nonzero-denominator obligations at evaluated positions,
   with guarded/unguarded cases and short-circuit regression tests.
4. **Consumer-driven extensions:** consider conversions, additional source
   forms, or containers individually when a concrete proof needs them.

These stages use the current Dafny pin. A later, separate numerical-error
design could relate an ideal result to an actual rounded result, including
rounding-induced branch differences. Such a relationship requires additional
proof; it does not follow from an idealized-real proof alone.

Faithful IEEE support is deferred. It would need its own backend acceptance
gate, per-format rounding/literals/conversions, NaN/infinity/signed-zero
semantics, execution-environment assumptions, and floating-container equality
model. The original detailed proposal remains in
[this PR's initial revision](https://github.com/midspiral/LemmaSwift/blob/afef59a1f002f29f33e415b4acf2ed5029e1fb55/DESIGN_FLOATING_POINT.md)
as research context, not a prerequisite or an implementation commitment.
MLX/Metal kernels and floating reductions likewise require separate models.
