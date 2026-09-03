# Swift `String` verification design

Status: **authoritative map for text support.** Stages 0–2 (#19, #21) and the second rung,
`utf8-bytes-1`, are implemented; this document records what is proved today, the profile family
that "strings of various kinds" lands as, and the decisions taken and open. Acceptance rules remain normative in
[SUBSET.md](Docs/SUBSET.md); lowering remains normative in
[SEMANTIC_TRANSLATION.md](Docs/SEMANTIC_TRANSLATION.md).

## 1. Problem: `String` support is several proof capabilities

Mapping Swift's spelling `String` to Dafny's spelling `string` is not enough. LemmaSwift must show
that each operation observed by verified Swift has the same mathematical meaning after lowering.

| Capability | Swift meaning to preserve | Status under `ascii-no-cr-1` |
|---|---|---|
| Value representation | Opaque native text with UTF-8, UTF-16, scalar, and `Character` views | ASCII scalar sequences without CR |
| Equality | Canonical equivalence | Sequence equality — proved to coincide on the domain |
| `.count` | Number of extended grapheme clusters | Sequence length — proved to coincide on the domain |
| Construction | Compiler-decoded literals, escapes, interpolation, mutation | Escaped/raw/multiline literals, decoded by swift-syntax itself; interpolation refused |
| Operations | The standard-library API surface | `isEmpty`, `+`, `hasPrefix`, `hasSuffix` — each proved exact; ordering, casing, indexing refused |

These capabilities are independent. A UTF-8-valid byte sequence does not by itself give Swift
equality, grapheme count, `Character`, or indexing semantics. Three small examples expose the
mismatch:

```swift
"\u{E9}" == "e\u{301}"  // true: canonically equivalent, different scalar sequences
"e\u{301}".count         // 1: one extended grapheme cluster, two scalars
"\r\n".count             // 1: CR-LF is one cluster, two ASCII scalars
```

## 2. Fundamental Swift–Dafny mismatch

LemmaSwift pins Dafny 4.11 with `unicode-char = true` written into every generated project
configuration. Dafny's `string` is `seq<char>` where each `char` is one Unicode scalar and `|s|`
counts scalars. Swift's `String` is a collection of `Character` values — extended grapheme
clusters.

| Concern | Swift | Dafny 4.11 | Verification consequence |
|---|---|---|---|
| Equality | Canonical equivalence | Extensional scalar-sequence equality | Requires a proved restricted domain or a normalization model |
| Count | Extended grapheme clusters | Scalar elements | Requires a proved segmentation model |
| Concatenation | May merge clusters across the join | Sequence length is additive | Count additivity must be proved, never assumed |
| Index | Opaque `String.Index` with provenance | Integer sequence index | Must not be translated directly |
| Unicode version | Pinned Swift runtime/toolchain | Dafny settings and modeled tables | Versions and table hashes belong in proof freshness |

Enabling Dafny Unicode characters only widens the range of one Dafny element. It does not turn a
Dafny `char` into a Swift `Character`, implement canonical equivalence, or count clusters.

## 3. A kind of string is a text profile

The unit of text support is not an operation but a **named, versioned text profile**:

- a **domain** — which values exist;
- an **equality semantics** and a **count semantics**, each proved to agree with Swift's on that
  domain;
- a **closed set of operations**, each proved exact — every admitted constructor and operation
  maps domain values to domain values and produces the value Swift would;
- an **identity** — a version string stamped into every proof header and tracked by freshness,
  so a proof states which model of text it was made under.

This is the established standards pattern for restricted text — PRECIS string profiles (RFC 8264)
name admitted strings and comparison rules; Ada's Ravenscar profile restricts a language for
analyzability — and Stages 1–2 already implemented its machinery: `textProfile` is module
configuration, `ascii-no-cr-1` is the identity, headers carry it, `proof-manifest.json` records
it, and a change flips freshness stale.

"Coherent support for strings of various kinds" therefore means a **family of such profiles**,
selected per module, each landing only with its evidence. One rule spans the family: **profiles
must agree at verified-call boundaries** — a module may not pass its strings into a module proved
under a different profile; the call is refused rather than coerced. (Still vacuous with two profiles: a verified call
resolves within its module — imported declarations are outside Raw IR — and a module has one
profile; normative for the ladder.)

## 4. The shipped profile: `ascii-no-cr-1`

```text
StringDomain(s) := forall i :: 0 <= i < |s| ==> (s[i] as int < 128 && s[i] as int != 13)
```

The domain is closed and sound for everything admitted: no two distinct all-ASCII scalar
sequences are canonically equivalent, and without CR every admitted scalar is its own grapheme
cluster — CR is excluded because segmentation joins CR followed by LF, which is also exactly why
concatenation is exact and count is additive on this domain (proved by real Dafny in the test
suite, not assumed).

What Stages 0–2 delivered, all under `allow-warnings = false`:

- **Literals decode as the compiler sees them** (#21): escapes, raw `#"…"#` delimiters, and
  multiline forms decode through swift-syntax's own `representedLiteralValue` — the pinned parser
  is the decoder, never a reimplementation — and the decoded value must lie in the domain.
  Interpolation stays refused. The specification lexer decodes its escape subset identically,
  and a cross-surface test pins that a contract's `"a\nb"` equals the body's.
- **Operations proved exact** (#21): `isEmpty` (`|s| == 0`), concatenation (sequence `+`, with
  `(a+b).count == a.count + b.count` a discharged theorem), `hasPrefix` (sequence `<=`),
  `hasSuffix` (guarded tail-slice). Under `swiftChecked`, concatenation routes through a prelude
  `ConcatString` carrying the combined-length `Int` bound. String ordering remains refused.
- **The profile is visible everywhere** (#19): parameters carry generated `requires`, results
  `ensures`, nested carriers preserve validity recursively; the header of every generated file
  states the profile and its trust sentence; `unicode-char = true` is pinned in the emitted
  Dafny project configuration; the manifest records the profile and freshness detects a change.

The one trusted premise, stamped into every header: **caller validation of the domain**.
Unverified callers must supply domain values; nothing at the boundary checks them. That premise
is Stage 3's subject.

Implementation anchors:
[`ASCII.swift`](toolchain/Sources/LemmaSwiftCompiler/Lexing/ASCII.swift),
[`LiteralExpressionResolver.swift`](toolchain/Sources/LemmaSwiftCompiler/Semantics/Resolution/Expressions/LiteralExpressionResolver.swift),
[`DafnyStringEscaping.swift`](toolchain/Sources/LemmaSwiftDafny/Backend/DafnyStringEscaping.swift),
[`VerificationTextProfile.swift`](toolchain/Sources/LemmaSwiftCompiler/IR/Verification/VerificationTextProfile.swift).
Evidence:
[`TextErgonomicsEndToEndTests.swift`](toolchain/Tests/LemmaSwiftEndToEndTests/TextErgonomicsEndToEndTests.swift),
[`TextProfileConfigurationTests.swift`](toolchain/Tests/LemmaSwiftWorkspaceTests/TextProfileConfigurationTests.swift),
plus the real-Dafny string cases in
[`DafnyEmissionEndToEndTests.swift`](toolchain/Tests/LemmaSwiftEndToEndTests/DafnyEmissionEndToEndTests.swift).

## 5. The second profile: `utf8-bytes-1`

```text
StringDomain(s) := true
```

Every Swift `String` is admitted. The value is modelled as its Unicode scalar sequence, which is
exactly Dafny's `string` under the pinned `unicode-char = true`: a Dafny `char` ranges over the
scalar values and excludes surrogates, as a Swift `String` does. So the domain needs no
obligation and no trust — validity is a fact of both type systems, not a premise a caller must
discharge — and the header sentence says so: *no caller premise*.

What the model decides, and what it refuses, follows from one question: does a scalar sequence
determine the Swift answer?

| Operation | Dafny meaning | Status |
|---|---|---|
| `s.utf8.count` | `UTF8Length(s)`, a prelude function summing RFC 3629 byte widths per scalar | exact — the encoding is per scalar |
| `s.unicodeScalars.count` | `\|s\|` | exact |
| `s.isEmpty` | `\|s\| == 0` | exact |
| `a + b` | `ConcatString(a, b)`: sequence `+` carrying the proved lemma `UTF8Length(a + b) == UTF8Length(a) + UTF8Length(b)`; under `swiftChecked` its precondition is Swift's trap condition, `InInt64(UTF8Length(a) + UTF8Length(b))` | exact — Swift concatenation appends scalars and does not normalise |
| literals | decoded by swift-syntax, spelled back one `\U{…}` per scalar | exact |
| `==`, `!=`, `contains` on `[String]` | — | **refused**: canonical equivalence is not scalar equality |
| `Set<String>`, `[String: V]` | — | **refused**: Swift hashes and looks up by canonical equivalence |
| `.count` | — | **refused**: grapheme clusters are not scalars |
| `hasPrefix`, `hasSuffix` | — | **refused**: Swift decides them by canonical equivalence |
| `Character`, ordering, indexing, interpolation | — | refused, as before |

Two of the forbidden shortcuts in section 8 are exactly what this rung does *not* do: byte
equality is never offered as Swift equality, and no count is offered as `.count`. Each refusal
names the view counts as the admitted alternative. The view counts are admitted under
`ascii-no-cr-1` too, where both are `|s|`.

Evidence: the length function, its additivity lemma, and the checked concatenation are proved by
real Dafny in the suite; a differential test spells the adversarial fixtures of section 8 —
composed and decomposed accents, Hangul, combining-only text, CR-LF, a ZWJ family, a flag, a
variation selector, an astral scalar, the four encoding-width boundaries — takes the expected
byte and scalar counts from the pinned Swift toolchain at test time, and has Dafny prove the
model reaches the same numbers; a negative test confirms Dafny refutes a wrong count. The
`examples/` workspace carries a `utf8Bytes` module (`LabelBudget.swift`) through the CLI and the
CI regeneration gate.

Implementation anchors:
[`VerificationTextProfile.swift`](toolchain/Sources/LemmaSwiftCompiler/IR/Verification/VerificationTextProfile.swift)
(the profile's admission decisions),
[`TextProfileRules.swift`](toolchain/Sources/LemmaSwiftCompiler/Semantics/Resolution/Expressions/TextProfileRules.swift)
(view counts and the profile's refusals),
[`DafnyTextPrelude.swift`](toolchain/Sources/LemmaSwiftDafny/Backend/DafnyTextPrelude.swift)
(the Dafny model),
[`DafnyTextPrinter.swift`](toolchain/Sources/LemmaSwiftDafny/Backend/DafnyTextPrinter.swift)
(operations by profile). Evidence:
[`TextProfileUTF8BytesEndToEndTests.swift`](toolchain/Tests/LemmaSwiftEndToEndTests/TextProfileUTF8BytesEndToEndTests.swift).

## 6. The ladder: profiles to come

| Rung | Domain and semantics | Evidence gate |
|---|---|---|
| `ascii-no-cr-1` — **shipped** | ASCII minus CR; sequence equality; exact concat/count | done (#19, #21) |
| **Stage 3 — the boundary** (cross-cutting, not a profile) | how unverified `String` enters a verified kernel | see the decision log below |
| `utf8-bytes-1` — **shipped** | every String as its scalar sequence; claims are scalar and UTF-8 byte counts — never Swift equality or count | done: proved length model and additivity, Swift-differential fixtures, refutation test (section 5) |
| `unicode-nfc` | scalar sequences with a pinned canonical-normalization key; equality = canonical equivalence via the key | UAX #15 `NormalizationTest.txt` conformance plus Swift differential corpus; `.count` and `Character` still refused |
| `grapheme` | adds `Character` and `.count` via pinned extended-grapheme segmentation | UAX #29 `GraphemeBreakTest.txt` conformance; clusters partition text and flatten back to canonically equivalent text |
| indexing and higher APIs | `String.Index`, views, slicing/mutation, casing, trimming, interpolation, hashing, String-backed raw enums | per-API preservation proof and Swift differential corpus |

A smaller grapheme-stable repertoire may be admitted before full Unicode, but only as a distinct
versioned profile whose language is closed under every admitted constructor and operation —
excluding combining marks alone is insufficient because CR-LF, ZWJ sequences, regional
indicators, Hangul, and boundary-sensitive concatenation remain.

## 7. Demand evidence from the case studies

Which rung pays is an empirical question the case studies already answer:

- **Talk Timer** stored arbitrary user labels and tags as UTF-8 `[UInt8]` with encoding validity
  as UI-boundary trust (register LS-08). That workaround *was* the `utf8-bytes` profile's use
  case, and the rung retires it: labels are `String` again, with claims about `.utf8.count`.
- **Rectangle** (RLS-10) verified its ASCII string tables (`WindowAction.aliasName` and the
  unblocked 129-case `name`), but `CycleSize.title`'s fraction glyphs need "a deliberate Unicode
  model rather than an unsound ASCII approximation" — the `unicode-nfc` profile's first customer.
- **Signal**'s shipped suite is ASCII-fine; message text would need `utf8-bytes` or higher, and
  is far outside the current annotations-only scope anyway.
- **LemmaScript parity**: the profile machinery and each rung's model are language-agnostic from
  the Typed IR down; the design should stay backportable, as with the `_pure` slot emission.

## 8. Required properties

Every profile, present and future, must satisfy:

1. No text restriction is implicit: generated obligations, or a distinct type, expose it.
2. Every constructor and operation is closed over its advertised domain.
3. One IR case is not support: resolver, lowerer, backend, diagnostics, and real-Dafny proof
   tests must land together (the IR scaffolding rule).
4. Mathematical and `swiftChecked` differ only in documented integer obligations.
5. Recursive and nested carriers preserve text validity.
6. A table, compiler, runtime, or Dafny-setting change invalidates old proof evidence — the
   profile identity and freshness fingerprint are where that binding lives.
7. External normalization, segmentation, or decoding is named as trust until verified.

Evidence must combine real Dafny proofs, Unicode's conformance files where applicable, and
differential tests against the pinned Swift toolchain — adversarial fixtures include
composed/decomposed accents, Hangul, combining-only text, CR-LF, emoji ZWJ sequences, flags,
variation selectors, astral scalars, and joins such as `"e" + "\u{301}"`. Differential tests
support a model; they never replace its proof.

Forbidden shortcuts, restated: mapping arbitrary Swift `String` or `Character` directly to Dafny
values; UTF-8 byte equality as Swift equality; `.count` as byte or scalar length; assuming NFC
input stays normalized after concatenation; silently trusting Foundation, ICU, Swift, or current
Unicode tables.

## 9. Decision log

**Decided — no generated runtime guards** (namin, 2026-08-30, #23). A generated admission check
would be the toolchain's first executable artifact: the tool is verification-only, and a runtime
guard is both limiting and a category change. The Stage-3 choice is therefore between:

- a **wrapper type** — a struct whose invariant is domain membership, validated once at a
  failable initializer; verified kernels take the wrapper, the type system carries the guarantee
  statically, and everything stays verification-only; costs API shape on every verified kernel;
- the **deliberate status quo** — caller validation stays a trusted premise, stamped into every
  proof header as it is today; zero API cost, and the trust is at least named where the proof is
  read.

Because the wrapper's cost lands on API shape, this should be decided **once for the profile
family**, not per rung — a wrapper, if chosen, is per-profile (`ASCIIText`, later `NFCText`).

**Decided — `utf8-bytes` models scalars, not bytes** (2026-09-02). The rung is named for what
it lets you claim, not for its representation. Representing text as a `seq<int>` of bytes would
have required a hand-written UTF-8 validity predicate — a trusted model of RFC 3629 in which one
wrong overlong or surrogate rule is an unsoundness — and a decoder behind every round-trip
claim. Dafny's `string` under `unicode-char = true` already has exactly a Swift `String`'s
domain, so the scalar model takes validity from the type systems of both sides and derives byte
claims from a proved length function. The round-trip evidence the ladder asked for became a
stronger form: the length model is checked against Swift's own runtime on the adversarial
fixtures, and a wrong count is shown to be refuted.

**Decided — the boundary question does not arise for `utf8-bytes`** (2026-09-02). Stage 3 asks
how a caller's premise is discharged; this rung has none. The wrapper-or-trust choice therefore
stays a choice for the profiles that carry a premise (`ascii-no-cr-1` today, `unicode-nfc`
later), decided once for those, unchanged by this rung.

**Open:**

- Wrapper type or stamped trust (above).
- Should full Unicode algorithms (normalization, segmentation) be proved in Dafny, or admitted
  as versioned trusted summaries with their table hashes in freshness?
- Which compiler artifact is authoritative for decoded literals' Unicode version and for Swift's
  normalization behavior?
- Which rung next: `unicode-nfc` is the highest-value and the first with UAX-conformance
  machinery; `grapheme` is what finally returns `.count`.

Primary references: [Swift Strings and Characters](https://docs.swift.org/swift-book/documentation/the-swift-programming-language/stringsandcharacters/),
[Dafny 4.11 strings and characters](https://dafny.org/v4.11.0/Compilation/StringsAndChars),
[Unicode normalization (UAX #15)](https://www.unicode.org/reports/tr15/),
[Unicode text segmentation (UAX #29)](https://www.unicode.org/reports/tr29/), and
[PRECIS (RFC 8264)](https://www.rfc-editor.org/rfc/rfc8264) for the profile pattern.
