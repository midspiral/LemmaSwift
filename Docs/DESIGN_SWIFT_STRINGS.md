# Design: Swift `String` and Text Profiles

> **Status:** Partially Implemented (`opaque` and `asciiNoCR` implemented in `tools/src/`; `utf8Bytes`, `unicodeNFC`, and `grapheme` deferred)  
> **Reference:** [SUBSET.md §Strings](SUBSET.md#strings), [SEMANTIC_TRANSLATION.md](SEMANTIC_TRANSLATION.md)  
> **Implementation:** [`tools/src/Core/text.swift`](../tools/src/Core/text.swift), [`tools/src/Frontend/expressions-stdlib.swift`](../tools/src/Frontend/expressions-stdlib.swift), [`tools/src/Core/dafny-support.swift`](../tools/src/Core/dafny-support.swift)  
> **Tests:** [`tools/test-text.sh`](../tools/test-text.sh), [`tools/fixtures/text-model-tests.swift`](../tools/fixtures/text-model-tests.swift), [`tools/fixtures/string-frontend.swift`](../tools/fixtures/string-frontend.swift), [`tools/fixtures/radix-closures.swift`](../tools/fixtures/radix-closures.swift)

---

## 1. Problem: Why Swift `String` Cannot Map Naively to Dafny `string`

Dafny 4.11 with `unicode-char = true` models `string` as `seq<char>` where each `char` is a Unicode scalar (`0x0000...0x10FFFF`, excluding surrogates) and `|s|` counts scalars. Swift's `String`, by contrast, is a collection of extended grapheme clusters (`Character`) whose equality is **Unicode canonical equivalence**:

```swift
"\u{E9}" == "e\u{301}"  // true: canonically equivalent, different scalar sequences
"e\u{301}".count         // 1: one extended grapheme cluster, two scalars
"\r\n".count             // 1: CR-LF is one cluster, two ASCII scalars
```

| Concern | Swift | Dafny `string` (`unicode-char = true`) | Verification consequence |
| --- | --- | --- | --- |
| Equality (`==`) | Unicode canonical equivalence (NFC/NFD) | Scalar-sequence equality | Requires either a canonical-NFC representation or a proved restricted domain |
| `.count` | Extended grapheme clusters | Scalar length | Requires either a proved cluster-1-to-1 domain (`asciiNoCR`) or a segmentation model |
| Concatenation (`+`) | May compose/merge clusters across the join (`"e" + "\u{0301}" == "é"`, `"\r" + "\n"`) | Additive sequence length | Count additivity must be proved on the domain, never assumed |
| Indexing | Opaque `String.Index` with provenance | Integer sequence index | Must preserve provenance/bounds, never lower raw integers |

To avoid unsound shortcuts, LemmaSwift organizes string verification around **named, versioned text profiles** configured per module via `textProfile` in `lemmaswift.toml`. Each profile defines:

1. a **domain** and any caller premise;
2. an **equality** and (where applicable) **count/indexing** semantics proved faithful to Swift on that domain;
3. a **closed set of admitted operations** (all unmodeled operations are rejected fail-closed); and
4. a **profile identity** stamped into generated proof headers and hashed in `proof-manifest.json` so profile changes invalidate freshness.

---

## 2. Profile Matrix

| `textProfile` | Profile identity | Status in `tools/` | Caller premise | Admitted surface |
| --- | --- | --- | --- | --- |
| `opaque` | `opaque-canonical-unicode-1` | **Implemented** | **None** (any valid Unicode Swift `String`) | Arbitrary non-interpolated Unicode literals (NFC-normalized), `==`, `!=`, `.isEmpty`, `Set<String>`, `Dictionary<String, V>`, `[String].contains`, raw-value `enum: String`. Rejects `.count`, `+`, `.hasPrefix`, `.hasSuffix`, `Character`, indexing. |
| `asciiNoCR` | `ascii-no-cr-1` | **Implemented** (current default) | ASCII scalars without `\r` (and `Int64` length bound under `swiftChecked`) | Everything in `opaque` (within ASCII-no-CR) plus `.count`, `+`, lexicographic `<`/`<=`/`>`/`>=`, `.hasPrefix`, `.starts(with:)`, `.hasSuffix`, `.uppercased()`, `.lowercased()`, `.first`, `.last`, `.prefix(_:)`, `.dropFirst(_:)`, `.dropLast(_:)`, `Substring` / `String(sub)` / `Substring(str)`, function-local `String.Index` (`startIndex`, `endIndex`, `index(_:offsetBy:)`, same-origin `==`/`!=`, slicing/subscripting), `Character`, `String(Character)`, `Array(string)`, `String.append(Character)`, `String.append(String)`, `for c in str` / `.reversed()`, collection closures on `String`, and pure ASCII `Int(str)` / `T(str, radix:)`. |
| `utf8Bytes` | `utf8-bytes-1` | **Deferred** (rejected by frontend) | None | Unrestricted scalar model for `.utf8.count`, `.unicodeScalars.count`, `.isEmpty`, `+`; refuses `==` and `.count`. |
| `unicodeNFC` | `unicode-nfc-1` | **Deferred** (rejected by frontend) | None (trusts pinned UCD NFC summary) | Canonical-equivalence equality on general Unicode via versioned UCD tables. |
| `grapheme` | `grapheme-1` | **Deferred** (rejected by frontend) | None (trusts pinned UAX #29 tables) | Grapheme `.count`, `Character`, `.hasPrefix`/`.hasSuffix` on general Unicode. |

String interpolation is rejected under all implemented profiles.

---

## 3. The `opaque` Text Profile (Canonical Unicode Strings)

### 3.1 Motivation

Real iOS and macOS apps use `String` in two fundamentally different ways:

1. **Opaque user-facing text & identifiers** (titles, notes, labels, tags, messages, map keys, raw enum values): domain logic passes them around, checks `.isEmpty`, compares with `==`/`!=`, and stores them in `Set<String>`, `Dictionary<String, V>`, and `[String]` — never indexing characters or counting grapheme clusters.
2. **Structural / inspectable strings** (protocol tokens, codecs, parsers): logic relies on `.count`, `+`, slicing, or radix parsing.

Using `asciiNoCR` for category (1) forces a painful caller premise: any non-ASCII user text (smart quotes `“...”`, em-dashes `—`, accented names like `José`, CJK/Arabic, or emoji) violates the domain premise. Conversely, formalizing full Unicode NFC normalization and UAX #29 segmentation in Dafny adds massive tables and SMT axioms that opaque text never needs.

`textProfile = "opaque"` closes this gap cleanly: **full Unicode Swift `String` support with zero caller premise, zero Unicode tables, and zero Dafny axioms**.

### 3.2 Semantic Foundation

In Swift, `String.==` is Unicode canonical equivalence (scalar equality after NFC), `s.isEmpty` holds iff `NFC(s) == ""`, and `Hashable` respects `==`. Modeling every valid Swift `String` by its canonical NFC scalar sequence therefore makes every admitted operation exact:

| Swift operation | Soundness under canonical NFC model |
| --- | --- |
| `s1 == s2`, `s1 != s2` | **Exact:** `NFC(s1) == NFC(s2)` iff Swift `s1 == s2`. |
| `s.isEmpty` | **Exact:** `NFC(s) == ""` iff Swift `s.isEmpty`. |
| `Set<String>`, `Dictionary<String, V>`, `[String].contains` | **Exact:** membership/lookup depend solely on canonical `==` / `Hashable`. |
| `.count`, `+`, `.hasPrefix`, `.hasSuffix`, `Character` | **Unsound** without grapheme/boundary normalization → **rejected fail-closed**. |

### 3.3 Zero-Axiom Dafny Representation

An uninterpreted `type SwiftText(==)` with bodyless `const` literals would be flagged by `dafny audit` and require pairwise distinctness axioms. Instead, [`text.swift`](../tools/src/Core/text.swift) emits a concrete, axiom-free wrapper datatype:

```dafny
// Text profile: opaque-canonical-unicode-1.
datatype SwiftText = OpaqueText(canonical: string)

predicate TextSequenceContains(values: seq<SwiftText>, target: SwiftText) {
  target in values
}
```

Why this works cleanly in Dafny 4.11+:

1. **Full Unicode scalar domain:** Dafny's `char` under `unicode-char = true` matches Swift's `Unicode.Scalar` domain 1-for-1; non-ASCII scalars emit as `\U{...}`.
2. **Zero `dafny audit` findings:** `SwiftText` is a normal inductive datatype with no `{:axiom}` and no bodyless declarations.
3. **Opaque abstraction boundary:** The translator never projects `.canonical` and never emits `|s|`, `s[i]`, or `+` under `opaque`. Every admitted operation lowers only to `OpaqueText("<nfc-escaped>")`, `a == b`, `s == OpaqueText("")`, or `TextSequenceContains(xs, x)`.
4. **Compile-time NFC normalization of literals:** `TextProfile.opaque.normalizeLiteral` uses Foundation's `precomposedStringWithCanonicalMapping` at translation time. Distinct canonical literals (`"stoic"` vs `"craft"`, `"\r\n"` vs `"\n"`) are proved unequal by datatype injectivity, while canonically equivalent spellings (`"é"` vs `"e\u{0301}"`) lower to the identical literal `OpaqueText("\U{E9}")`.

**Authored Dafny proof discipline:** Hand-authored `.dfy` proofs under `opaque` must treat `SwiftText` as opaque and never inspect `.canonical` length or elements.

---

## 4. The `asciiNoCR` Text Profile (Structural ASCII Strings)

### 4.1 Domain Invariant

```dafny
predicate IsASCIIWithoutCR(s: string) {
  forall i :: 0 <= i < |s| ==> s[i] as int < 128 && s[i] as int != 13
}

type SwiftText = s: string | IsASCIIWithoutCR(s) && |s| <= 9223372036854775807 witness ""
```

On this domain, every scalar is its own extended grapheme cluster and no two distinct strings are canonically equivalent. Excluding `\r` eliminates the only ASCII multi-scalar cluster (`\r\n`), making concatenation exact and `.count` strictly additive (`|a + b| == |a| + |b|`).

The one trusted premise — stamped into generated headers — is **caller validation of the domain** for unverified callers entering verified functions. (LemmaSwift deliberately stays verification-only and does not synthesize executable runtime guards.)

### 4.2 Modeled Structural Operations (Zero Axioms)

Under `asciiNoCR`, [`text.swift`](../tools/src/Core/text.swift), [`expressions-stdlib.swift`](../tools/src/Frontend/expressions-stdlib.swift), and [`dafny-support.swift`](../tools/src/Core/dafny-support.swift) model:

- **Literals:** decoded via SwiftSyntax (`representedLiteralValue`) and rejected if any scalar is `>= 128` or `\r`.
- **Core operations:** `==`, `!=`, `.count`, `.isEmpty`, `+` (checked length bound under `swiftChecked`), `.hasPrefix`, `.starts(with:)`, `.hasSuffix`, `.uppercased()` (`DafnySupportNeeds.asciiUppercased`), `.lowercased()` (`DafnySupportNeeds.asciiLowercased`), `.first`, `.last`, `.prefix(_:)`, `.dropFirst(_:)`, `.dropLast(_:)` (`DafnySupportNeeds.dropLast`), `String.append(String)`, `Substring(str)` / `String(sub)`.
- **Lexicographic ordering (`<`, `<=`, `>`, `>=`):** lowered via on-demand `AsciiLexLess` with a proved, zero-axiom strict total order lemma (`DafnySupportNeeds.asciiLexLess`). On ASCII-no-CR strings, Swift's canonical scalar-wise `<` agrees identically with byte/scalar lexicographic order.
- **Sound function-local `String.Index` and `Substring` (`DafnySupportNeeds.textIndex`, `SI-09`, `SI-31`):** `String.Index` is modeled as a 3-field provenance record:
  ```dafny
  type SwiftTextOrigin = n: int | n >= 1 witness 1
  datatype SwiftTextIndex = SwiftTextIndex(source: SwiftText, origin: int, offset: int)
  function SwiftTextIndexEq(a: SwiftTextIndex, b: SwiftTextIndex): bool
    requires a.origin > 0 && a.source == b.source && a.origin == b.origin
  { a.offset == b.offset }
  ```
  `DafnyLowering` (`tools/src/Core/transform.swift`) tracks monotonic per-binding/per-mutation origins so equal-content slices or mutated bindings get distinct origins, `startIndex`/`endIndex`/`index(_:offsetBy:)`/subscripting/slicing (`s[a..<b]`, `s[..<n]`, `s[n...]`, `s[...]`) check both bounds and exact origin match, and `validateVerificationFunctions` (`tools/src/Core/builtins.swift`) isolates `String.Index` strictly to function-local scope (rejecting `String.Index` in function signatures, calls, stored properties, enum payloads, `Set`, and `Dictionary`).
- **`Character` (`DafnySupportNeeds.characters`):** modeled as a single ASCII-no-CR character (`SwiftCharacter`), supporting 1-character literals, `String(Character)`, `Array(string)`, `String.append(Character)`, `for c in str`, `for c in str.reversed()`, and pure collection closures (`map`, `compactMap`, `filter`, `allSatisfy`, `contains`).
- **Pure ASCII radix parsing (`DafnySupportNeeds.parseAsciiInt` / `parseAsciiRadix`):** `Int(str)` and `T(str, radix: r)` (`2...36`) lower to zero-axiom pure Dafny parsers matching Swift's exact sign/digit/overflow rules and returning `Option<T>`.

---

## 5. Choosing Between `opaque` and `asciiNoCR`

| Workload | Recommended `textProfile` |
| --- | --- |
| User-authored text, international strings, smart quotes, emoji, tags, IDs, dictionary keys (`==`, `!=`, `.isEmpty`, `Set`/`Dictionary`) | `textProfile = "opaque"` |
| ASCII protocol tokens, parsers, formatters, or codecs needing `.count`, `+`, `<`, slicing, `Character`, or radix parsing | `textProfile = "asciiNoCR"` |

Multiple `[[modules]]` in `lemmaswift.toml` may share a `sourceRoot` with disjoint `sources` lists when some files in a directory need `opaque` and others need `asciiNoCR`.

---

## 6. Deferred Profiles and Future Unicode Work

The earlier `toolchain/` prototype explored three additional profiles (`utf8Bytes`, `unicodeNFC`, `grapheme`) that are **intentionally not connected** in the `tools/` frontend:

- **`utf8Bytes`**: models unrestricted scalar sequences with a proved RFC 3629 `UTF8Length(s)` function, admitting `.utf8.count`, `.unicodeScalars.count`, `.isEmpty`, and `+` while refusing `==` and `.count`.
- **`unicodeNFC` & `grapheme`**: require versioned Unicode Character Database (UCD / UAX #15 / UAX #29) tables and trusted per-literal summaries, because Dafny/Boogie cannot symbolically evaluate thousand-entry Unicode tables inside ordinary proofs and because Swift's `.count` follows the host OS's Unicode version (cluster boundaries shift between Unicode 16.0 and 17.0).

If any of these profiles are re-introduced in `tools/`, they must uphold these invariants:

1. No text restriction is implicit: every premise or UCD table version is stamped in proof headers and hashed in `proof-manifest.json`.
2. Never equate UTF-8 byte equality with Swift `==`, or scalar/byte count with `.count`.
3. Never assume NFC strings stay normalized across `+` without an explicit boundary model.
4. Any future `grapheme` profile must declare and enforce its supported Unicode/Swift runtime version policy rather than silently proving against one Unicode version while executing on another.
