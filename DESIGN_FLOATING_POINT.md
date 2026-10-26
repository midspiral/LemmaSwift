# Swift Float and Double verification design

Status: proposed, October 26, 2026. This document enables no new source forms
and changes no dependency pins. The current [subset](Docs/SUBSET.md) rejects
floating-point types. Implementation references below target the `tools/`
verifier at `89a9c28474e29386839c6dc6474473bfe8d363a3`.

## 1. Decision and motivation

Design one floating-point model with distinct binary32 (`Float`) and binary64
(`Double`) types. Preserve Swift's IEEE operations in executable code **and in
contracts**. Keep this model independent of `integerModel`; neither checked nor
mathematical integer verification supplies floating-point semantics.

Start with scalar `Float` values, classification, and comparisons. Add Float
arithmetic, Double, conversions, and container operations in separate changes.
Prefer Dafny's developing native floating-point support, subject to the backend
gate in section 4. Do not admit source floats until that gate passes.

The motivating [RE-USE Apple inference library](https://github.com/quangng2000/reuse-apple/tree/c3dbe9e6cf1a8ed054e7a7f65d08a5dccd35306f)
uses FP32 samples and numerical kernels. An initial case study verified an
integer frame-count helper and a conditional EOF budget. Floating-point support
would enable proofs of scalar validation and bounds around audio processing.
It would not by itself verify MLX arrays, neural layers, or Metal execution.
Buffering and integer-accounting proofs can continue independently.

## 2. Proof claim and execution domain

For an admitted function, a successful check should establish its contracts
under the author's preconditions using the selected floating format and each
operation's defined rounding. Supported Swift traps, such as a later checked
conversion to `Int`, must also be proved absent.

The initial execution domain is the validated Apple arm64 CPU/Swift toolchain,
with round-to-nearest, ties-to-even, gradual underflow, and no unmodeled change
to the floating-point environment. Record the target and compiler options.
Reject options that permit unmodeled reassociation, finite-only assumptions,
flush-to-zero, or contraction of distinct operations. A proof does not insert
runtime environment checks or establish these conditions for external code.

Parameters may be finite, infinite, NaN, subnormal, or either signed zero.
Do not add a hidden finiteness precondition. Ordinary floating overflow and
division by zero can produce infinities or NaN without an integer-style trap.
`ensures result.isFinite` is a property to prove when requested, not a universal
type invariant. Swift's [FloatingPoint contract](https://docs.swift.org/latest/documentation/swift/floatingpoint/)
defines these operations and special values.

The initial model describes observable numerical values, not NaN payloads or
all IEEE exception state. Reject `bitPattern`, `init(bitPattern:)`, signaling-NaN
tests, NaN sign/payload observations, raw memory casts, and floating exception
flags until their representation and effects have a faithful model.

## 3. Semantics that translation must preserve

### Formats and literals

Carry binary32 or binary64 through compiler facts, IR values, calls, literals,
and emitted operations. Do not widen Float expressions to Double or reals.
Bind primitive types, operators, conversions, and properties to the compiler's
selected standard-library declarations; similarly spelled overloads are not
evidence of a supported primitive.

Literal decoding must reproduce the compiler-selected destination format and
rounding, including decimal/hexadecimal spelling, overflow, subnormals, and
signed zero. Do not parse a Float literal through host Double: an intermediate
rounding can change the result. Obtain exact constant evidence or use an exact
literal conversion validated against the pinned compiler; reject unsupported
literal forms rather than guessing. Unary minus must respect the typed literal:
on Swift 6.1.2, `let x: Float = -0` gives positive zero while `-0.0` gives negative
zero. Backend constant construction must preserve the admitted value exactly.

### Operations and equality

Give `+`, `-`, `*`, `/`, and unary negation explicit floating operations, with
source evaluation order and one rounding per ordinary operation. Distinguish
fused `addingProduct` from multiplication followed by addition; defer FMA,
remainders, square root, and transcendental functions to separately modeled
operations. Integer truncating division/remainder helpers must never handle
floating expressions.

Use an explicit IEEE equality predicate for Swift scalar `==`; `!=` is its
Boolean negation. NaN is not equal to itself, and positive and negative zero
compare equal. Ordered comparisons with NaN are false. Consequently, neither
reflexivity of source equality nor rewriting `!(x < y)` to `x >= y` is valid.
Internal logical identity in the backend must remain distinct from Swift `==`.

**Do not enable structural equality recursively for floating-containing types.**
Swift arrays can short-circuit equality when storage is shared before comparing
elements. On Swift 6.1.2, an array containing NaN equals itself and a shared
alias, but not a separately constructed array containing the same NaN bits.
The [standard-library implementation](https://github.com/swiftlang/swift/blob/swift-6.1.2-RELEASE/stdlib/public/core/Array.swift#L1729-L1750)
contains that identity shortcut. Neither native sequence equality nor
unconditional elementwise IEEE equality represents every such execution.

Initially refuse equality of arrays, optionals, or nominals containing floats,
including nested forms and equality-based collection queries. Optional payload
equality also cannot inherit datatype equality: an optional containing NaN is
unequal to itself in the local probe. A later optional `== nil` operation may
test presence without comparing its payload. Later container admission must
have its own semantics and tests; merely adding Float to `supportsEquality`
would be unsound.

### Contracts and conversions

Floating expressions in `requires`, `ensures`, assertions, and invariants use
the same format, rounding, and IEEE comparisons as the Swift body. The current
mathematical specification-arithmetic rule remains a rule about **integers**.
An eventual exact-real projection or numerical-error specification must be
explicit, define its relationship to the rounded value, and require finiteness.

Treat each compiler-selected conversion separately. Float-to-Double,
Double-to-Float, integer-to-float, truncating float-to-integer, and failable exact
initializers have different rounding, range, and failure behavior. Ordinary
Swift conversion is not automatically Dafny's exact `as` conversion. A future
float-to-Int operation must establish finiteness and that the truncated value
fits the destination; the bound must not itself be rounded through an unsafe
floating representation. No implicit conversion admission in the first slices.

## 4. Backend decision and prerequisite gate

As of this review, the latest stable Dafny release is
[4.11.0](https://github.com/dafny-lang/dafny/releases/tag/v4.11.0), also the current
LemmaSwift pin. A local `dafny resolve` probe with `fp32` and `fp64` failed with
undeclared-type errors on that version. The
[development implementation](https://github.com/dafny-lang/dafny/blob/de36f2ec1f9c530080eff7929ae28229f45da069/docs/DafnyRef/Types.md#sec-floating-point-type)
at `de36f2ec1f9c530080eff7929ae28229f45da069` provides both types. This is not
evidence that a released upgrade is available or that the development build is
ready for LemmaSwift's existing proof corpus.

Prefer a validated native FP backend over introducing custom IEEE arithmetic
into Dafny 4.11.0. The candidate lowering needs semantic adapters:

- Swift scalar equality uses `fp32.Equal` / `fp64.Equal`, never bare Dafny `==`
  in either body or specification. Native Dafny equality does not have Swift's
  NaN and signed-zero behavior.
- Use the candidate's IEEE `Add`, `Sub`, `Mul`, `Div`, `Neg` and ordered-comparison
  methods. Native operator well-formedness checks exclude some NaN/infinity
  cases that are valid Swift computations. Do not turn those backend checks
  into silently strengthened Swift preconditions.
- Validate each conversion separately. The candidate's existence of a rounded
  conversion method is not evidence of complete, tested translation support.

The candidate [SMT bindings](https://github.com/dafny-lang/dafny/blob/de36f2ec1f9c530080eff7929ae28229f45da069/Source/DafnyCore/Verifier/BoogieGenerator.cs#L1237-L1343)
use floating-point sorts and rounding operations. However,
[SMT-LIB FloatingPoint](https://smt-lib.org/theories-FloatingPoint.shtml) has a
single NaN value per format; it cannot distinguish payloads or quiet/signaling
NaNs. Native Dafny equality must therefore not be described as full Swift
bit-pattern equality. The representation-observing exclusions in section 2 are
required for this candidate.

Before changing any supported pin, a separate backend experiment must:

1. Pin the Dafny build, solver, and relevant options; validate scalar edge cases
   and inspect representative generated SMT for the intended FP operations.
2. Run differential checks against Swift plus proof-negative counterexamples,
   using the intended compiler, target, and optimization settings.
3. Run the existing integer/text/nominal/workspace regression gates, verify proof
   preservation, and measure representative FP verification times and timeouts.
4. Record a backend acceptance decision and installation/reproducibility plan.
   Until accepted, source floating-point admission remains disabled.

No development Dafny build was installed or tested end to end for this document.
If native support cannot be adopted, keep the feature disabled. A custom verified
bit-vector encoding would need a separate design and validation effort;
uninterpreted operations with assumed contracts do not fulfill this proposal.

## 5. Compiler integration and model identity

The first implementation should remain within the existing flat pipeline:

- [types.swift](tools/src/types.swift) and [ir.swift](tools/src/ir.swift): add
  distinct format-bearing types and explicit FP constants/operations. Admit only
  the types and carriers implemented by the active stage. Keep structural
  equality eligibility separate from scalar floating comparison support.
- [expressions.swift](tools/src/expressions.swift), [sourcekit.swift](tools/src/sourcekit.swift),
  and [resolve.swift](tools/src/resolve.swift): preserve compiler-selected types,
  operation identities, literal interpretation, and conversions in both the
  original program and temporary specification helpers.
- [transform.swift](tools/src/transform.swift) and [dafny.swift](tools/src/dafny.swift):
  implement both executable and logical FP lowering. Current integer-oriented
  unary and division/remainder paths need explicit type dispatch. Unsupported
  operations must fail before emitting a successful proof artifact.
- [config.swift](tools/src/config.swift) and [workspace.swift](tools/src/workspace.swift):
  add opt-in configuration, versioned semantics identity, backend checks, and
  freshness inputs. Existing non-FP workspaces retain their current defaults.

Proposed configuration: `floatingPointModel = "ieee754"`, default `"disabled"`,
independent of `integerModel`. **This key is not implemented and is currently
rejected.** The unconfigured CLI must require an equivalent explicit opt-in;
the first implementation can restrict admission to configured modules.

Stamp a versioned identity, such as `swift-ieee754-cpu-v1`, into proof headers and
manifests. Include admitted formats/operations, literal-conversion version,
compiler/target/flags, rounding/subnormal assumptions, Dafny/solver identity,
and adapter hashes. Changes must invalidate floating-proof freshness. Current
manifests record compiler context and source/proof hashes but do not yet carry
this FP identity or explicit backend/solver identity.

Diagnostics should name the missing model: unsupported format or operation,
unresolved primitive binding, conversion, floating-container equality,
representation observation, incompatible backend, or execution mode. Do not
silently reinterpret any of these as integer or real arithmetic.

## 6. First useful proof and validation cases

The intended first scalar slice can prove a finite sample clamp. This is a
**future acceptance example**, not a claim that today's LemmaSwift accepts it:

```swift
//@ verify
//@ requires value.isFinite
//@ ensures \result.isFinite
//@ ensures \result >= -1.0 && \result <= 1.0
func clampSample(_ value: Float) -> Float {
  if value < -1.0 { return -1.0 }
  if value > 1.0 { return 1.0 }
  return value
}
```

Test both formats with positive/negative zero, smallest subnormal, normal
boundaries, greatest finite magnitude, infinities, NaN, and literal halfway
cases. Include positive proofs and required failures, rather than only comparing
generated text. Important negative properties include unconditional `x == x`,
`(x + 1) - x == 1`, arithmetic associativity, and unconditional result finiteness.
Test body and specification translation separately and together.

Local Swift 6.1.2 probes confirmed Float rounding at `16_777_216 + 1`, overflow to
infinity, `0 / 0` becoming NaN, smallest-subnormal halving to zero, distinct
reciprocal signs for equal signed zeros, and a difference between multiply/add
and `addingProduct`. They also confirmed the array/optional equality behavior
above. These probes motivate permanent regressions; they are not validation of
an implemented LemmaSwift FP translator. Repeat them on the supported Swift
toolchain, with the selected optimization modes, during the backend gate.

## 7. Delivery as small PRs

1. **Backend gate:** isolated conformance experiment, reproducible pins, proof
   counterexamples, and compatibility results. No source-type admission.
2. **Scalar Float:** concrete non-generic free functions, parameters/results,
   locals, compiler-validated literals/constants (including signed literals such
   as `-1.0` and `-0.0`), `isFinite`/`isNaN`, scalar comparisons, and existing
   Boolean control flow. Cover special values; reject general arithmetic,
   conversions, generic floating constraints, and floating containers.
3. **Float arithmetic:** only `+`, `-`, `*`, `/`, unary negation, and their typed
   specification equivalents, including negation of a variable. Prove intended
   properties without hiding IEEE exceptional results. Keep FMA/remainder/
   transcendentals deferred.
4. **Double:** reuse the architecture with binary64 constants, operations,
   bounds, and an independent edge-case suite. No implicit widening of Float.
5. **Conversions:** separate changes for format conversion and integer
   conversion, with explicit rounding, failure, and range obligations.
6. **Value containers and further operations:** admit each carrier and operation
   independently; resolve floating equality before enabling equality-dependent
   APIs. MLX, FFT, vector reductions, and Metal require separate semantic models.

Each implementation PR updates the acceptance matrix only for its completed
slice. Broader CPU support, FMA, real-valued error bounds, and GPU proofs require
their own evidence. Metal's [math options](https://developer.apple.com/documentation/metal/mtlcompileoptions/fastmathenabled)
can change floating behavior; a CPU scalar proof does not establish a GPU kernel
claim merely because both use 32-bit values.
