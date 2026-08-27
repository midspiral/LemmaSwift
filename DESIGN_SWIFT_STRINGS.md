# Swift `String` verification design

Status: **Stages 0 and 1 are implemented; broader text support is proposed.** This document stages
LS-08 without changing the accepted source subset. Current acceptance rules remain normative in
[SUBSET.md](Docs/SUBSET.md), and current lowering remains normative in
[SEMANTIC_TRANSLATION.md](Docs/SEMANTIC_TRANSLATION.md).

## 1. Problem: `String` support is several proof capabilities

Mapping Swift's spelling `String` to Dafny's spelling `string` is not enough. LemmaSwift must show
that each operation observed by verified Swift has the same mathematical meaning after lowering.

| Capability | Swift meaning to preserve | Current status |
|---|---|---|
| Value representation | Opaque native text with UTF-8, UTF-16, scalar, and `Character` views | Restricted to ASCII scalar sequences without CR |
| Equality | Canonical equivalence | Native Dafny sequence equality only on the restricted domain |
| `.count` | Number of extended grapheme clusters | Dafny sequence length only on the restricted domain |
| Construction | Compiler-decoded literals, escapes, interpolation, and mutation | Plain printable literals only |
| Indexing and views | `String.Index` plus view-specific boundaries | Refused |

These are independent. A UTF-8-valid byte sequence does not by itself give Swift equality,
grapheme count, `Character`, or indexing semantics.

Three small examples expose the mismatch:

```swift
"\u{E9}" == "e\u{301}"  // true: canonically equivalent, different scalar sequences
"e\u{301}".count         // 1: one extended grapheme cluster, two scalars
"\r\n".count             // 1: CR-LF is one cluster, two ASCII scalars
```

LS-08 is therefore a deliberate soundness boundary, not an encoding bug. Arbitrary user labels
and tags cannot enter the verified core as `String` today. Carrying their UTF-8 bytes as `[UInt8]`
is a transport workaround, not full Swift text verification.

## 2. Fundamental Swift-Dafny mismatch

LemmaSwift pins Dafny 4.11 and explicitly emits `unicode-char = true` in every generated project.
Dafny's `string` is therefore `seq<char>`, where each `char` is one Unicode scalar value and `|s|`
counts scalars. Swift's
`String` is a collection of `Character` values, where each `Character` is one extended grapheme
cluster.

| Concern | Swift | Dafny 4.11 | Verification consequence |
|---|---|---|---|
| Equality | Canonical equivalence | Extensional scalar-sequence equality | Requires a proved restricted domain or normalization model |
| Count | Extended grapheme clusters | Scalar elements | Requires a proved segmentation model |
| Concatenation | May merge clusters across the join | Sequence length is additive | Count cannot be assumed additive |
| Index | Opaque `String.Index` with provenance | Integer sequence index | Must not be translated directly |
| Unicode version | Behavior comes from the pinned Swift runtime/toolchain | Behavior comes from Dafny settings and modeled tables | Versions and table hashes belong in proof freshness |

Enabling Dafny Unicode characters only widens the range of one Dafny element. It does not turn a
Dafny `char` into a Swift `Character`, implement canonical equivalence, or count grapheme clusters.

## 3. Promise and current trust boundary

The governing rule is:

> Admit a Swift text operation only when its result agrees with the emitted Dafny operation for
> every value in a visible, preserved domain. Otherwise fail closed.

Stage 0 uses this domain:

```text
StringDomain(s) :=
  forall i :: 0 <= i < |s| ==> (s[i] as int < 128 && s[i] as int != 13)
```

This is a closed sound domain for the operations currently admitted. No two distinct all-ASCII
scalar sequences are canonically equivalent, and without CR every admitted scalar forms its own
grapheme cluster. CR is excluded because Unicode segmentation joins CR followed by LF.

The restriction is emitted, not hidden:

- parameters receive generated Dafny `requires` clauses;
- results receive generated `ensures` clauses;
- mutable locals receive loop invariants;
- optionals, sequences, structs, enums, and recursive datatypes preserve nested validity;
- `swiftChecked` additionally proves that `|s|` fits Swift `Int64`; mathematical mode retains
  `StringDomain` but omits that length bound.

A successful proof is conditional on those generated preconditions. LemmaSwift does not insert a
Swift runtime validator, so unverified callers and UI adapters must validate, encode, or remain
outside the claim.

### Value domain versus literal syntax

The value domain permits ASCII controls other than CR, quotes, and backslashes. Literal
construction is intentionally narrower: empty or single-line printable ASCII bytes 32...126,
excluding double quote and backslash. Escapes, raw or multiline syntax, interpolation, controls,
and Unicode are refused until their decoded Swift value can be established exactly and emitted
safely.

Within Stage 0, verified code may store, pass, and return restricted strings, compare them with
`==`/`!=`, use body `.count`, and use specification `.count`/`.length`. Swift `Character`, string
subscripts, concatenation, ordering, case conversion, normalization, trimming, hashing, and
String-backed raw enums remain unavailable. Existing IR cases for some text operations are
scaffolding, not supported semantics.

Current implementation anchors are
[`ASCII.swift`](toolchain/Sources/LemmaSwiftCompiler/Lexing/ASCII.swift),
[`VerificationTextProfile.swift`](toolchain/Sources/LemmaSwiftCompiler/IR/Verification/VerificationTextProfile.swift),
[`LiteralExpressionResolver.swift`](toolchain/Sources/LemmaSwiftCompiler/Semantics/Resolution/Expressions/LiteralExpressionResolver.swift),
[`StructuralEquality.swift`](toolchain/Sources/LemmaSwiftCompiler/Semantics/Resolution/Types/StructuralEquality.swift),
[`DafnyType.swift`](toolchain/Sources/LemmaSwiftDafny/Backend/DafnyType.swift), and
[`DfyConfig.swift`](toolchain/Sources/LemmaSwiftWorkspace/Rendering/DfyConfig.swift). Focused evidence
lives in [`ASCIIStringLiteralTests.swift`](toolchain/Tests/LemmaSwiftCompilerTests/ASCIIStringLiteralTests.swift),
[`RangeObligationTests.swift`](toolchain/Tests/LemmaSwiftDafnyTests/RangeObligationTests.swift),
[`RestrictedStringSemanticsTests.swift`](toolchain/Tests/LemmaSwiftEndToEndTests/RestrictedStringSemanticsTests.swift),
[`StringCarrierObligationTests.swift`](toolchain/Tests/LemmaSwiftEndToEndTests/StringCarrierObligationTests.swift),
and [`TextProfileWorkspaceTests.swift`](toolchain/Tests/LemmaSwiftWorkspaceTests/TextProfileWorkspaceTests.swift).

## 4. Translation architecture

```mermaid
flowchart TD
  A["Swift String value"] --> B{"StringDomain holds?"}
  B -->|"Stage 0: yes"| C["Verification string: scalar sequence"]
  C --> D["Dafny sequence equality and length"]
  B -->|"no or unknown"| E["Reject or keep outside verified core"]
  F["Future compiler-decoded text evidence"] --> G["Pinned normalization model"]
  F --> H["Pinned grapheme segmentation model"]
  G --> I["Swift-compatible equality"]
  H --> J["Swift-compatible count and Character"]
  I --> K["Operation-specific Verification IR"]
  J --> K
```

For broader Unicode support, the frontend must carry the compiler-decoded value and the proof
model must carry a text-profile identity. That identity binds the Swift compiler/stdlib, Dafny
Unicode-character setting, Unicode/UAX version, table hashes, and generator version. Missing or
stale required evidence must prevent a successful verification; syntax-only reconstruction is not
authoritative.

## 5. Staged implementation

| Stage | Capability | Exit gate |
|---|---|---|
| **0 — restricted strings (implemented)** | ASCII without CR; visible validity; equality/count; plain printable literals | Existing nested-validity and real-Dafny tests remain green |
| **1 — harden the profile (implemented)** | Named/versioned `swiftStringASCIIWithoutCRV1`; explicit `unicode-char = true`; focused equality, literal, nested-carrier, and caller-boundary tests | Config and proof freshness detect profile or semantic-setting changes |
| **2 — ASCII ergonomics** | Compiler-faithful decoded escapes/raw/multiline literals; then closure-preserving `isEmpty`, concatenation, prefix/suffix | Every constructor preserves `StringDomain`; checked concatenation proves its new length fits |
| **3 — explicit boundary type** | Decide between a generated runtime guard and a distinct restricted-string wrapper | Conversion has a visible checked or trusted contract; arbitrary `String` never enters silently |
| **4 — arbitrary-text transport** | Verify UTF-8 byte validity and encode/decode round trips | Claims remain about bytes and decoding only, not Swift equality/count |
| **5 — Unicode equality** | Scalar representation plus a pinned, verified canonical-normalization key | UAX #15 conformance and Swift differential evidence; `.count` and `Character` still refused |
| **6 — grapheme semantics** | Pinned extended-grapheme segmentation, `Character`, and `.count` | UAX #29 conformance; clusters partition text and flatten back to canonically equivalent text |
| **7 — indexing and higher APIs** | `String.Index`, views, slicing/mutation, casing, trimming, interpolation, hashing, raw enums | Each API has its own preservation proof and Swift differential corpus |

A smaller grapheme-stable repertoire may be admitted before full Unicode, but only as a distinct
versioned profile. Its accepted language must be closed under every admitted constructor and
operation; excluding combining marks alone is insufficient because CR-LF, ZWJ sequences, regional
indicators, Hangul, and boundary-sensitive concatenation remain.

## 6. Required properties and evidence

Every later stage must preserve these invariants; Stage 1 closed the settings-freshness gap:

1. No text restriction is implicit; generated obligations or a distinct type expose it.
2. Every constructor and operation is closed over its advertised domain.
3. One IR case is not support: resolver, lowerer, backend, diagnostics, and proof tests must land.
4. Mathematical and `swiftChecked` profiles differ only in documented integer obligations.
5. Recursive and nested carriers preserve text validity.
6. Before broader Unicode support, a table, compiler, runtime, or Dafny-setting change invalidates
   old proof evidence.
7. External normalization, segmentation, or decoding is named as trust until verified.

Stage 1 evidence combines real Dafny proofs with adversarial accepted/rejected boundary tests.
Stages 5 and 6 must additionally use Unicode's `NormalizationTest.txt` and
`GraphemeBreakTest.txt` plus differential tests against the pinned Swift toolchain. Their fixtures
include composed/decomposed accents, Hangul, combining-only text, CR-LF, emoji modifiers and ZWJ
sequences, flags, variation selectors, astral scalars, and joins such as `"e" + "\u{301}"`.
Differential tests support the model; they do not replace its proof.

Shortcuts that remain forbidden include mapping arbitrary Swift `String` or `Character` directly
to Dafny values, using UTF-8 byte equality as Swift equality, defining `.count` as byte/scalar
length, assuming NFC input stays normalized after concatenation, or silently trusting Foundation,
ICU, Swift, or current Unicode tables.

## 7. Open decisions

- Keep a restricted interpretation of source `String`, or introduce a distinct wrapper type?
- Should LemmaSwift generate a runtime admission guard or require adapters to supply one?
- Which Talk Timer operations justify the cost beyond UTF-8 transport?
- Should full Unicode algorithms be proved in Dafny or admitted as versioned trusted summaries?
- Which compiler artifact is authoritative for decoded literals and Swift's Unicode version?

Primary references: [Swift Strings and Characters](https://docs.swift.org/swift-book/documentation/the-swift-programming-language/stringsandcharacters/),
[Dafny 4.11 strings and characters](https://dafny.org/v4.11.0/Compilation/StringsAndChars),
[Unicode normalization (UAX #15)](https://www.unicode.org/reports/tr15/), and
[Unicode text segmentation (UAX #29)](https://www.unicode.org/reports/tr29/).
