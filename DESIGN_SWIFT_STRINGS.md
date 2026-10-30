# Swift `String` verification design

Status: **historical text-model design and migration reference.** The profile
implementations and validation results below describe the previous verifier
and retained backend models. The current frontend admits only `asciiNoCR`,
with a smaller operation set; it rejects `utf8Bytes`, `unicodeNFC`, and
`grapheme`. Use [the current string subset](Docs/SUBSET.md#strings) for
source-to-proof acceptance. This document preserves the broader design and
its trust assumptions, not a claim that all stages are connected today.

## 1. Problem: `String` support is several proof capabilities

Mapping Swift's spelling `String` to Dafny's spelling `string` is not enough. LemmaSwift must show
that each operation observed by verified Swift has the same mathematical meaning after lowering.

| Capability | Swift meaning to preserve | Status today, by profile (§4–§8) |
|---|---|---|
| Value representation | Opaque native text with UTF-8, UTF-16, scalar, and `Character` views | Unicode scalar sequences — restricted to ASCII without CR under `ascii-no-cr-1`, unrestricted under the other three |
| Equality | Canonical equivalence | Sequence equality, proved to coincide on the domain (`ascii-no-cr-1`); refused (`utf8-bytes-1`); equality of NFC normal forms through a trusted summary (`unicode-nfc-1`, `grapheme-1`) |
| `.count` | Number of extended grapheme clusters | Sequence length, proved to coincide on the domain (`ascii-no-cr-1`); refused (`utf8-bytes-1`, `unicode-nfc-1`); cluster count through a trusted summary (`grapheme-1`) |
| Construction | Compiler-decoded literals, escapes, interpolation, mutation | Escaped/raw/multiline literals, decoded by swift-syntax itself, admitted when in the domain (every profile); interpolation of Int/UInt8/Bool/String defined in Dafny (every profile) and of `Character` (`grapheme-1` only) |
| Operations | The standard-library API surface | `isEmpty`, `+`, view counts (every profile); `hasPrefix`/`hasSuffix` (`ascii-no-cr-1`, `grapheme-1`); `Character` and the cluster APIs (`grapheme-1`); ordering, casing, `String.Index` refused everywhere |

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
| Unicode version | The runtime's own data, set by the OS or toolchain; cluster boundaries may move between releases | Modeled tables, one set per supported version | Versions and table hashes belong in proof freshness; a segmentation claim names the version range it holds on |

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
selected per module, each landing only with its evidence — four are shipped today (§4–§7). One
rule spans the family: **profiles must agree at verified-call boundaries** — a module may not
pass its strings into a module proved under a different profile; the call is refused rather than
coerced. (Still vacuous with four profiles: a verified call resolves within its module — imported
declarations are outside Raw IR — and a module has exactly one profile; it becomes normative the
day cross-module calls exist.)

## 4. The first profile: `ascii-no-cr-1`

```text
StringDomain(s) := forall i :: 0 <= i < |s| ==> (s[i] as int < 128 && s[i] as int != 13)
```

The domain is closed and sound for everything admitted: no two distinct all-ASCII scalar
sequences are canonically equivalent, and without CR every admitted scalar is its own grapheme
cluster — CR is excluded because segmentation joins CR followed by LF, which is also exactly why
concatenation is exact and count is additive on this domain (proved by real Dafny in the test
suite, not assumed).

What Stages 0–2 delivered, all under `allow-warnings = false` (a historical snapshot of the first
cut — interpolation, refused then, landed later in §8, and every item below now holds across the
family, not only this profile):

- **Literals decode as the compiler sees them** (#21): escapes, raw `#"…"#` delimiters, and
  multiline forms decode through swift-syntax's own `representedLiteralValue` — the pinned parser
  is the decoder, never a reimplementation — and the decoded value must lie in the domain.
  The specification lexer decodes its escape subset identically, and a cross-surface test pins
  that a contract's `"a\nb"` equals the body's.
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
| `Character`, ordering, indexing | — | refused, as before |
| interpolation, `enum E: String` | see §8 | interpolation is admitted (profile-wide); String raw enums are refused here, since they need `==` |

Two of the forbidden shortcuts in section 11 are exactly what this rung does *not* do: byte
equality is never offered as Swift equality, and no count is offered as `.count`. Each refusal
names the view counts as the admitted alternative. The view counts are admitted under
`ascii-no-cr-1` too, where both are `|s|`.

Evidence: the length function, its additivity lemma, and the checked concatenation are proved by
real Dafny in the suite; a differential test spells the adversarial fixtures of section 11 —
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

## 6. The third profile: `unicode-nfc-1`

```text
StringDomain(s) := true
a == b          := NFC(a) == NFC(b)
```

The scalar model of `utf8-bytes-1`, plus Swift's `==`. Swift compares strings by canonical
equivalence, which is equality of NFC normal forms, so `==` and `!=` lower to `NFC(a) == NFC(b)`
and `NFC(a) != NFC(b)`. Nothing about the domain is trusted; what is trusted is **normalization
itself, as a versioned summary**:

- The toolchain carries its own UAX #15 implementation (`LemmaSwiftUnicode`): full canonical
  decomposition, canonical ordering, canonical composition, Hangul arithmetic, over tables
  generated from the Unicode 16.0.0 Character Database — one version suffices, since Unicode's
  stability policy fixes NFC for assigned characters — with the UCD source digests and a fingerprint of the tables
  compiled in. `scripts/generate-unicode-tables.py` regenerates them.
- Its evidence is the standard's own: every line of `NormalizationTest.txt` (19,965 cases) is
  checked for `NFC(c1) == NFC(c2) == NFC(c3) == c2` and `NFC(c4) == NFC(c5) == c4`; every scalar
  the file does not list is checked to be a fixed point; and Swift itself is the second oracle —
  its `==` must agree with equality of normal forms on the whole corpus, within and across lines.
- Dafny never normalizes. `NFC` is an opaque `function {:axiom}` whose postconditions are the
  properties of canonical equivalence — `IsNFC(NFC(s))` and `IsNFC(s) ==> NFC(s) == s` (idempotence
  without a recursive postcondition), emptiness preserved — plus **the normal form of every
  literal the module spells**, one axiom each, computed by the implementation above. Concatenation
  routes through `ConcatString`, which additionally carries `NFC(a + b) == NFC(NFC(a) + NFC(b))`,
  so `a == b` gives `a + c == b + c` under equality by normal form.
- The header names the trust: *TRUSTED normalization summary (Unicode 16.0.0 tables
  `<fingerprint>`, UAX #15 conformance-tested)*, and the profile identity carries the version and
  fingerprint (`unicode-nfc-1+ucd16.0.0-<fingerprint>`), so a table change flips freshness stale.

| Operation | Dafny meaning | Status |
|---|---|---|
| `==`, `!=` | `NFC(a) == NFC(b)` / `!=` | exact, relative to the trusted summary |
| `s.utf8.count`, `s.unicodeScalars.count`, `isEmpty`, `+`, literals | as `utf8-bytes-1` | exact — counts are about the raw scalars, as Swift reports them |
| contract literals `"\u{E9}"` | decoded by the specification lexer to the same scalar | exact — cross-surface, as with `\n` |
| `.count`, `Character` | — | **refused**: grapheme segmentation |
| `hasPrefix`, `hasSuffix` | — | **refused**: Swift decides them Character by Character — `"x\u{300}\u{301}".hasPrefix("x\u{300}")` is false — so they need segmentation, not only equality |
| `Set<String>`, `[String: V]`, `contains` on `[String]`, `==` on `[String]` and String-bearing structs | — | **refused**: Dafny's structural comparison of a container is scalar equality, not normal-form equality |

Evidence: real Dafny proves that a decomposed literal equals its composed form, that `!=` is the
negation, that equality is a congruence for concatenation, that emptiness survives normalization,
and that byte counts stay on the raw value; negative tests confirm the axioms give nothing away —
`"x" == "y"`, `"cafe" == "caf\u{E9}"`, and `s == "abc"` for an unconstrained `s` are all
refuted. The `examples/` workspace carries a `unicodeNFC` module (`CanonicalNames.swift`)
through the CLI and the CI gate.

Implementation anchors:
[`CanonicalNormalization.swift`](toolchain/Sources/LemmaSwiftUnicode/CanonicalNormalization.swift),
[`NormalizationTables.swift`](toolchain/Sources/LemmaSwiftUnicode/NormalizationTables.swift),
[`DafnyNormalizationPrelude.swift`](toolchain/Sources/LemmaSwiftDafny/Backend/DafnyNormalizationPrelude.swift),
[`SpecificationEscapes.swift`](toolchain/Sources/LemmaSwiftCompiler/Annotations/SpecificationEscapes.swift).
Evidence:
[`NormalizationConformanceTests.swift`](toolchain/Tests/LemmaSwiftUnicodeTests/NormalizationConformanceTests.swift),
[`TextProfileUnicodeNFCEndToEndTests.swift`](toolchain/Tests/LemmaSwiftEndToEndTests/TextProfileUnicodeNFCEndToEndTests.swift).

## 7. The fourth profile: `grapheme-1`

```text
StringDomain(s) := true
a == b          := NFC(a) == NFC(b)
s.count         := |Clusters(s)|
Character       := a string s with |Clusters(s)| == 1
```

`unicode-nfc-1` plus segmentation. Swift's `.count` counts extended grapheme clusters, a
`Character` is one, and `hasPrefix`/`hasSuffix` compare Characters — so all three rest on a second
trusted summary, built exactly like the first:

- `LemmaSwiftUnicode` gains a UAX #29 implementation (rules GB1–GB13 and GB999, including GB9c
  Indic conjuncts and GB11 emoji ZWJ sequences) over tables generated per supported Unicode
  version — 16.0.0 and 17.0.0 today — from `GraphemeBreakProperty.txt`, `emoji-data.txt`, and
  `DerivedCoreProperties.txt`, with digests and a fingerprint per version compiled in.
- Evidence: every line of each version's `GraphemeBreakTest.txt` is checked against that
  version's tables, clusters are checked to partition the text, and the host Swift is the second
  oracle — `Array(String)` must segment some supported version's whole corpus exactly as its
  model does, which also places the host inside the range. Swift 6.1.2 matched 16.0.0; the
  Swift 6.3.3 host this was last checked on (2026-09-04) matches neither (one disagreement
  against 16.0.0, eight against 17.0.0), so that test currently fails there — an open policy
  question recorded in §12, not a reason to weaken the gate.
- Cluster boundaries have no cross-version stability guarantee: Unicode 17.0 removed
  Extended_Pictographic from 689 code points, so `"\u{2701}\u{200D}\u{2701}"` is one cluster
  under 16.0.0 and two under 17.0.0. A literal is therefore spelled only when every supported
  version segments it alike; otherwise `semantic.text.literal-unstable-across-unicode` refuses
  it. Everything Dafny knows about any other string is the shape of a segmentation, which no
  version changes — so a proof holds on every runtime in the range.
- Dafny never segments. `Clusters` is a `function {:axiom}` whose postconditions are the shape
  of any segmentation — every cluster non-empty, `Flatten(Clusters(s)) == s`, empty iff empty —
  plus the clusters of every literal the module spells, one axiom each. Everything else is
  **defined, not assumed**: `GraphemeCount(s) == |Clusters(s)|`, bounded by `|s|` through a proved
  lemma; `HasPrefix`/`HasSuffix` compare clusters pairwise by `NFC`, which is how Swift compares
  Characters; `Character` is a Dafny `string` carrying `|Clusters(c)| == 1`.
- The header names both trusts, the version range, and every fingerprint; the identity carries
  them (`grapheme-1+ucd16.0.0-…+seg16.0.0..17.0.0-…`).

| Operation | Dafny meaning | Status |
|---|---|---|
| `s.count` | `GraphemeCount(s)` | exact, relative to the trusted summary |
| `Character` (type, literal, `==`) | `string` with `\|Clusters(c)\| == 1`; literal admitted when it is one cluster; `==` by normal form | exact |
| `hasPrefix`, `hasSuffix` | cluster-wise normal-form comparison | exact — `"x\u{300}\u{301}".hasPrefix("x\u{300}")` is proved **false**, as Swift says |
| `==`, counts, `isEmpty`, `+`, literals | as `unicode-nfc-1` | exact |
| `(a + b).count == a.count + b.count` | — | **refuted** by Dafny, never assumed: a join may merge clusters |
| `Set<String>`, `[String: V]`, `contains` on `[String]` | — | refused, as before |
| a literal the supported Unicode versions segment differently | — | **refused**: its cluster axiom would not hold on every runtime in the range |
| `first`/`last`, `Array(s)`, count-based slicing, `contains(Character)`, iteration | defined on `Clusters` | shipped — §8 |
| `String.Index` | — | deferred (§8) |

Evidence: real Dafny proves the counts Swift's runtime reports on the adversarial fixtures
(CR-LF, ZWJ family, two flags and a lone third indicator, a Devanagari conjunct, Hangul jamo,
Thai spacing mark, a ZWJ between letters, heart with variation selector), the affix cases above,
Character equality, and the checked bound on `.count`; and refutes count additivity and an
unrelated prefix. The `examples/` workspace carries a `grapheme` module (`DisplayBudget.swift`).

Implementation anchors:
[`GraphemeSegmentation.swift`](toolchain/Sources/LemmaSwiftUnicode/GraphemeSegmentation.swift),
[`SegmentationTables.swift`](toolchain/Sources/LemmaSwiftUnicode/SegmentationTables.swift),
[`DafnySegmentationPrelude.swift`](toolchain/Sources/LemmaSwiftDafny/Backend/DafnySegmentationPrelude.swift).
Evidence:
[`GraphemeBreakConformanceTests.swift`](toolchain/Tests/LemmaSwiftUnicodeTests/GraphemeBreakConformanceTests.swift),
[`TextProfileGraphemeEndToEndTests.swift`](toolchain/Tests/LemmaSwiftEndToEndTests/TextProfileGraphemeEndToEndTests.swift).

## 8. The higher APIs, first cut

Not a profile: a set of operations, each **defined** on a model an earlier rung established,
each landing with a preservation argument and a Swift differential where one applies.

| API | Definition | Where |
|---|---|---|
| `"\(n)"` for `Int`/`UInt8` | `IntToString`, a Dafny function — minus sign, no leading zeros, `"0"` — proved to yield ASCII decimal text; a differential test pins it to Swift's `"\(n)"` on fixtures | every profile |
| `"\(b)"` for `Bool` | `BoolToString`: `"true"`/`"false"` | every profile |
| `"\(s)"`, `"\(c)"` | the String itself; a Character as the one-cluster string it is | every profile / `grapheme` |
| segments | the frontend decodes each text segment through swift-syntax's own decoder, one synthetic literal per segment, so escapes in interpolated literals are the compiler's; the pieces fold into the profile's concatenation | every profile |
| `enum E: String` | raw values are String literals (or the case name); `rawValue` projects the literal; `E(rawValue:)` is a first-match chain compared by **the profile's equality** — sequence under `ascii-no-cr-1`, normal form under the normalizing profiles; duplicates are judged by scalar sequence, as Swift's compiler judges literals | profiles that model `==` |
| `s.first`, `s.last` | `FirstCluster`/`LastCluster`: an `Option` of the cluster | `grapheme` |
| `Array(s)` | `Clusters(s)` as `[Character]` | `grapheme` |
| `String(c)`, `String(s)` | identity | `grapheme` / every profile |
| `s.prefix(n)`, `s.dropFirst(n)`, `s.dropLast(n)` | whole clusters, flattened; a negative `n` is a precondition — Swift traps — and a larger one clamps, as Swift clamps; the result is typed `String`, since a `Substring` counts and compares as its text | `grapheme` |
| `s.contains(c)` | some cluster of `s` is normal-form-equal to `c` | `grapheme` |
| `for c in s` | the loop over `Clusters(s)`, each `c` a Character | `grapheme` |

Two stability axioms join the segmentation summary for the slices: the clusters of a prefix
of clusters are those clusters, and likewise a suffix. Both hold of UAX #29 because every rule
looks only behind — GB9c, GB11, GB12–13 carry state from earlier scalars, none looks ahead
past the next — so cutting at a cluster boundary changes no other boundary. They are the
trust the slicing APIs add; `ContainsCluster`, the counts of slices, and the loop need nothing
else. Normalization gains one axiom too: ASCII text is its own normal form (no ASCII scalar
decomposes or composes), which is what lets a rendered integer compare under `==`.

Evidence: real Dafny proves interpolation claims under both the sequence and the normalizing
equality, the decimal renderings of a fixture set against Swift's own `"\(n)"`, String raw
enums reconstructing a decomposed spelling, slice counts, first/last emptiness, Character-wise
`contains` (true and false), and a loop over Characters; a negative slice is refuted as the
trap it is. Refused, and tested so: interpolating a type with no defined rendering, String raw
enums under `utf8-bytes-1`, and the cluster APIs under any profile without segmentation.

**Deferred, deliberately**: casing (`lowercased`/`uppercased` need a third summary — the full
case mappings — and are not length-preserving), trimming (Foundation, not the standard library),
`String.Index` itself (the count-based slices above cover the verified use), and hashing —
`Set<String>`/`[String: V]` under a normalizing profile could be modelled as sets and maps of
normal forms, exact for membership, count, and equality, but *not* for iteration: Swift yields
the stored spelling, whose byte count the normal form does not preserve. That restriction needs
its own design before the collections are admitted.

Implementation anchors:
[`InterpolationResolver.swift`](toolchain/Sources/LemmaSwiftCompiler/Semantics/Resolution/Expressions/InterpolationResolver.swift),
[`TextClusterRules.swift`](toolchain/Sources/LemmaSwiftCompiler/Semantics/Resolution/Expressions/TextClusterRules.swift),
[`RawEnumValueResolver.swift`](toolchain/Sources/LemmaSwiftCompiler/Semantics/Resolution/Types/RawEnumValueResolver.swift),
[`DafnyDescriptionPrelude.swift`](toolchain/Sources/LemmaSwiftDafny/Backend/DafnyDescriptionPrelude.swift).
Evidence:
[`TextHigherAPIsEndToEndTests.swift`](toolchain/Tests/LemmaSwiftEndToEndTests/TextHigherAPIsEndToEndTests.swift).

## 9. The ladder: profiles to come

| Rung | Domain and semantics | Evidence gate |
|---|---|---|
| `ascii-no-cr-1` — **shipped** | ASCII minus CR; sequence equality; exact concat/count | done (#19, #21) |
| **Stage 3 — the boundary** (cross-cutting, not a profile) | how unverified `String` enters a verified kernel | see the decision log below |
| `utf8-bytes-1` — **shipped** | every String as its scalar sequence; claims are scalar and UTF-8 byte counts — never Swift equality or count | done: proved length model and additivity, Swift-differential fixtures, refutation test (section 5) |
| `unicode-nfc-1` — **shipped** | scalar sequences; equality = canonical equivalence through a trusted, versioned NFC summary | done: UAX #15 `NormalizationTest.txt` conformance, Swift-`==` differential on the corpus, real-Dafny proofs and refutations (section 6) |
| `grapheme-1` — **shipped** | adds `Character`, `.count`, and the affix queries via a trusted, versioned segmentation summary | done: UAX #29 `GraphemeBreakTest.txt` conformance, partition check, Swift-segmentation differential, real-Dafny proofs and refutations per supported Unicode version, cross-version literal admission (section 7) |
| higher APIs — **first cut shipped** | interpolation, String-backed raw enums, `first`/`last`, `Array(s)`, `String(c)`, count-based slices, `contains(Character)`, iteration (section 8); casing, trimming, `String.Index`, and hashing deferred with reasons | done for the shipped set: per-API definition, real-Dafny proofs, Swift differential for renderings |

A smaller grapheme-stable repertoire may be admitted before full Unicode, but only as a distinct
versioned profile whose language is closed under every admitted constructor and operation —
excluding combining marks alone is insufficient because CR-LF, ZWJ sequences, regional
indicators, Hangul, and boundary-sensitive concatenation remain.

## 10. Demand evidence from the case studies

Which rung pays is an empirical question the case studies already answer:

- **Talk Timer** stored arbitrary user labels and tags as UTF-8 `[UInt8]` with encoding validity
  as UI-boundary trust (register LS-08). That workaround *was* the `utf8-bytes` profile's use
  case, and the rung retires it: labels are `String` again, with claims about `.utf8.count`.
- **Rectangle** (RLS-10) verified its ASCII string tables (`WindowAction.aliasName` and the
  unblocked 129-case `name`), but `CycleSize.title`'s fraction glyphs need "a deliberate Unicode
  model rather than an unsound ASCII approximation" — the `unicode-nfc` profile's first customer,
  now available: under `unicodeNFC` those tables verify with `==` meaning what Swift means.
- **Signal**'s shipped suite is ASCII-fine; message text would need `utf8-bytes` or higher, and
  is far outside the current annotations-only scope anyway.
- **LemmaScript parity**: the profile machinery and each rung's model are language-agnostic from
  the Typed IR down; the design should stay backportable, as with the `_pure` slot emission.

## 11. Required properties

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

## 12. Decision log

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

**Decided — normalization is a versioned trusted summary, not a Dafny proof** (2026-09-02).
The open question was whether to prove the Unicode algorithms in Dafny or admit them as trusted
summaries with their table hashes in freshness. Two probes settled it: Dafny 4.11 cannot reason
about a 200-entry `map` literal ("element might not be in domain") and a 2,000-entry one crashes
Boogie's type checker after 22 s, while a 900-branch `if` chain verifies in 0.7 s — so the
tables could be encoded, but a full normalizer evaluated symbolically inside every proof about a
literal would be fragile where it is not slow. The summary is instead a conformance-tested Swift
implementation whose per-literal results reach Dafny as axioms, with the properties of canonical
equivalence stated non-recursively (an `IsNFC` marker for idempotence; concatenation congruence
through the concatenation wrapper). A wrong table, a wrong axiom, or a version drift is the
unsoundness here — which is why the UCD digests and the table fingerprint are compiled in and
the identity carries them, and why the conformance file is vendored and pinned rather than
fetched. Proving the algorithm in Dafny remains possible later without changing any proof's
meaning: the axioms would become theorems.

**Decided — the grapheme profile is faithful to a declared range of Unicode versions, not to a
pinned toolchain** (2026-09-04, superseding the 2026-09-02 pin). Swift's `.count` follows the
Unicode data of the standard library the program runs on, which the OS sets, and cluster
boundaries have no stability guarantee: Unicode 17.0 removed Extended_Pictographic from 689
code points, so `"\u{2701}\u{200D}\u{2701}"` is one cluster under 16.0.0 tables and two on a
Swift 6.3.3 host, as review of #53 showed. Pinning Swift 6.1.2 was documented but never
enforced, and enforcing it would leave every newer runtime out. Instead the segmentation
tables are generated per version, the profile names the range it carries, each version's
corpus is checked against its own tables, the host Swift must match one of them, and a literal
is spelled only when every version segments it alike — the one place a proof depends on a
specific boundary. Adding a release is generating its tables, vendoring its corpus, and
listing it in `SegmentationTables.supported`. Normalization stays single-version: Unicode's
stability policy fixes NFC for assigned characters.

**Decided — the higher APIs are defined, not summarized** (2026-09-02). Interpolation's
renderings are Dafny functions with proofs, not axioms; slices and lookups are definitions on
`Clusters`; a String raw enum's initializer is the profile's own equality. The only new trust
is the two stability axioms of section 8 and normalization's ASCII fixed point, each argued
from the standard's rules. `Substring` is typed as `String`: for counting and comparing, which
is all the subset does with one, the two are the same text. Deferred APIs are listed with the
reason each needs a design of its own.

**Decided — `Character` is a one-cluster string** (2026-09-02). Dafny's `char` is a scalar and a
Swift `Character` is a cluster of any length, so `Character` lowers to `string` carrying
`|Clusters(c)| == 1`, admitted only under `grapheme`; a literal in Character position is checked
to be one cluster by the same segmentation summary that later spells it. `hasPrefix` and
`hasSuffix` were confirmed to be Character-wise, not normal-form-prefix — the two differ on
`"x\u{300}\u{301}"` — which is why they arrive with this rung and not the previous one.

**Decided — the boundary question does not arise for `utf8-bytes`** (2026-09-02). Stage 3 asks
how a caller's premise is discharged; this rung has none. Nor do `unicode-nfc-1` and
`grapheme-1`: their domains are unrestricted, and what they trust is the normalization and
segmentation summaries, named in the header — a different kind of trust from a caller premise.
The wrapper-or-trust choice is therefore a choice for `ascii-no-cr-1` alone today, decided once
for any future profile that restricts its domain.

**Open — the `grapheme` host-compatibility policy** (2026-09-04). The decision above makes the
profile faithful to the versions it carries and asks the host Swift to match one of them, but
that check lives only in the test suite (`theHostSwiftSegmentsLikeASupportedVersion`); `check`
accepts `textProfile = "grapheme"` on any host. On the current Swift 6.3.3 host the check fails —
one disagreement against 16.0.0, eight against 17.0.0 — so a proof made there is a claim about
runtimes in the carried range, not about that host, and nothing at the CLI says so. Two ways to
close it, neither taken yet: add and identify a segmentation model that matches every supported
Swift runtime exactly (its identity joining the profile identity and freshness) while keeping the
whole-corpus gate; or fail closed when `grapheme` is selected outside an explicitly supported,
enforced toolchain/runtime set, and say so in the README and the header sentence. The runtime the
verified Swift executes on is what matters, not only the compiler that generated the proof. The
conformance test is not to be weakened to make CI green.

**Open:**

- Wrapper type or stamped trust (above).
- The `grapheme` host policy (above).
- Which next: casing as a third summary (full case mappings, with the non-length-preserving
  cases named), or String-keyed collections under normalization with the iteration restriction
  designed in.

Primary references: [Swift Strings and Characters](https://docs.swift.org/swift-book/documentation/the-swift-programming-language/stringsandcharacters/),
[Dafny 4.11 strings and characters](https://dafny.org/v4.11.0/Compilation/StringsAndChars),
[Unicode normalization (UAX #15)](https://www.unicode.org/reports/tr15/),
[Unicode text segmentation (UAX #29)](https://www.unicode.org/reports/tr29/), and
[PRECIS (RFC 8264)](https://www.rfc-editor.org/rfc/rfc8264) for the profile pattern.
