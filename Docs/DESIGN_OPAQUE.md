# Design: The `opaque` Text Profile (Canonical Unicode Strings)

## 1. Motivation

Real Swift applications — especially mobile and desktop apps — use `String` in two fundamentally different ways:

1. **Opaque user-facing text & identifiers**: notes, sayings, titles, author names, labels, tags, messages, map keys, and enum raw values. Application domain logic stores these strings, passes them around, checks `.isEmpty`, compares them with `==` / `!=`, and stores them in `Set<String>`, `Dictionary<String, V>`, and `[String]`. It **never** indexes characters, slices substrings, or reasons about grapheme lengths.
2. **Structural / inspectable strings**: protocol tokens, parsers, or formatters that rely on `.count`, `+`, `.hasPrefix`, or `.hasSuffix`.

Previously, LemmaSwift only supported `textProfile = "asciiNoCR"`, which models `String` as an ASCII scalar sequence without `\r`. While `asciiNoCR` is sound for structural operations (every ASCII scalar without `\r` is a single canonical grapheme cluster, so scalar equality matches `String.==` and scalar count matches `.count`), it forces a painful caller premise on ordinary apps: **any non-ASCII user text** (smart quotes `“...”`, em-dashes `—`, accented names like `José` or `Montaigne`, Japanese/Chinese/Arabic text, or emoji) violates the premise and must be stripped at the UI boundary.

At the other extreme, trying to formalize all of Unicode NFC normalization and UAX #29 extended grapheme cluster segmentation inside Dafny requires tens of thousands of lines of Unicode tables, version-pinned resource generators, and heavy SMT axioms — complexity that 95% of verified domain modules never need.

The **`opaque`** text profile (`textProfile = "opaque"`, profile identity `opaque-canonical-unicode-1`) closes this gap cleanly: **full Unicode Swift `String` support with zero caller premise, zero Unicode tables, and zero Dafny axioms**.

---

## 2. Semantic Foundation

In Swift's standard library, `String` equality (`==`) is defined by **Unicode Canonical Equivalence** (equivalent to scalar-for-scalar equality after Unicode Normalization Form C, NFC, or NFD):

- `"é"` (`U+00E9`) `==` `"e\u{0301}"` (`U+0065 U+0301`) is `true` in Swift.
- `"\r\n"` `==` `"\n"` is `false` in Swift (even though `"\r\n".count == 1`).
- `s.isEmpty` is `true` if and only if `s == ""` (only the empty string has an empty canonical form).
- `String`'s `Hashable` conformance respects `==` (canonically equivalent strings hash identically and represent the same key in `Set<String>` and `Dictionary<String, V>`).

Notice what this means: if every valid Swift `String` is represented mathematically by its **canonical NFC scalar sequence**, then:

| Swift operation | Soundness under canonical NFC model |
| --- | --- |
| `s1 == s2`, `s1 != s2` | **Exact**: `NFC(s1) == NFC(s2)` iff Swift `s1 == s2`. |
| `s.isEmpty` | **Exact**: `NFC(s) == ""` iff Swift `s.isEmpty`. |
| `Set<String>`, `Dictionary<String, V>` | **Exact**: membership and lookup are governed by `==` / `Hashable`. |
| `[String].contains(x)` | **Exact**: sequence membership using canonical `==`. |
| Passing, storing, returning, `Codable` | **Exact**: value semantics over canonical values. |
| `s.count` | **Unsound** without grapheme segmentation (`"👨‍👩‍👧‍👦".count == 1`, `"\r\n".count == 1`) → **rejected**. |
| `s1 + s2` | **Unsound** without NFC composition at the boundary (`"e" + "\u{0301}" == "é"`) → **rejected**. |
| `s.hasPrefix(p)`, `s.hasSuffix(p)` | **Unsound** without grapheme/canonical boundary rules → **rejected**. |

---

## 3. Dafny Representation (Zero Axioms, Zero Audit Findings)

A tempting mistake in Dafny is to declare an uninterpreted abstract type `type SwiftText(==)` with bodyless `const` declarations for string literals. That fails LemmaSwift's zero-trust goal because `dafny audit` flags every bodyless `type` and `const` as an unverified assumption, and distinct literals would require pairwise inequality axioms.

Instead, `textProfile = "opaque"` emits a concrete, axiom-free wrapper datatype in `__LemmaSwiftSupport.dfy`:

```dafny
// Text profile: opaque-canonical-unicode-1.
// No caller premise: every valid Swift String is modeled by its canonical NFC scalar sequence.
// Admits ==, !=, .isEmpty, Set<String>, Dictionary<String, V>, and [String].contains;
// character/length operations (.count, +, .hasPrefix, .hasSuffix) are rejected fail-closed.
datatype SwiftText = OpaqueText(canonical: string)

predicate TextSequenceContains(values: seq<SwiftText>, target: SwiftText)
{
  target in values
}
```

Why this works cleanly in Dafny 4.11+:

1. **Full Unicode scalar domain**: Dafny 4's default `--unicode-char:true` defines `char` as the set of all Unicode scalar values (`0x0000...0x10FFFF` excluding surrogates), which matches Swift's `Unicode.Scalar` domain 1-for-1. Escaped literals use `\U{...}` for non-ASCII scalars.
2. **Zero `dafny audit` findings**: `SwiftText` is an ordinary inductive datatype with no `assume`, no `{:axiom}`, and no bodyless `type`/`const`.
3. **Opaque abstraction boundary**: The LemmaSwift translator **never** projects `.canonical`, never emits `|s|` or `s[i]`, and never emits `+` on `SwiftText` under `opaque`. Every string operation lowers only to:
   - literal: `OpaqueText("<nfc-escaped>")`
   - `==` / `!=`: `(a == b)` / `!(a == b)`
   - `.isEmpty`: `(s == OpaqueText(""))`
   - `[String].contains(x)`: `TextSequenceContains(xs, x)`
4. **Automatic literal distinctness & canonical equivalence**:
   - At translation time, every Swift string literal is normalized to NFC via Apple Foundation's `String.precomposedStringWithCanonicalMapping` (1 line of Swift, zero repository tables).
   - Distinct canonical literals (`"stoic"` vs `"craft"`, `""` vs `"hello"`, `"\r\n"` vs `"\n"`) are automatically proved unequal by Dafny's datatype injectivity.
   - Canonically equivalent literals written differently in Swift source (`"é"` vs `"e\u{0301}"`) normalize to the exact same Dafny literal `OpaqueText("\U{E9}")`, matching Swift's runtime `"é" == "e\u{0301}"`.

---

## 4. Soundness Scope & Assumptions

- **No caller premise for valid Swift Strings**: Any valid Swift `String` (ASCII, Latin accents, smart punctuation, CJK, Arabic, RTL, combining marks, emoji, `\r\n`) may cross into a `textProfile = "opaque"` verified module without sanitization.
- **Boundary condition (invalid UTF-8)**: Swift's `String` can technically hold ill-formed UTF-8 bytes constructed via `String(decoding:as:)` only after replacement with `U+FFFD` (which is a valid Unicode scalar); raw invalid UTF-8 is only possible through unsafe/legacy Objective-C bridging. Like Swift's own `UnicodeScalarView`, `opaque` assumes well-formed Unicode scalar sequences.
- **Authored Dafny proof discipline**: Hand-authored `.dfy` proofs should treat `SwiftText` as opaque (never inspect `.canonical` length or characters, because `.canonical` is an NFC representation, not a grapheme-cluster sequence).
- **Fail-closed surface**: Calling `.count`, `+`, `.hasPrefix`, or `.hasSuffix` on `String` under `textProfile = "opaque"` fails immediately during frontend translation with a source-located `TranslationError`.

---

## 5. Choosing Between `opaque` and `asciiNoCR`

| Need | Recommended `textProfile` |
| --- | --- |
| User-authored text, international strings, smart quotes, emoji, tags, IDs, dictionary keys (`==`, `!=`, `.isEmpty`, `Set`/`Dictionary`) | `textProfile = "opaque"` |
| ASCII protocol strings or kernels that need `.count`, `+`, `.hasPrefix`, `.hasSuffix` with additive length semantics | `textProfile = "asciiNoCR"` |

Workspace configuration in `lemmaswift.toml`:

```toml
version = 1

[[modules]]
name = "MyAppCore"
sourceRoot = "Sources/MyAppCore"
proofRoot = "Proofs/MyAppCore"
integerModel = "mathematical"
textProfile = "opaque"
```
