# LemmaSwift examples

This directory contains annotated Swift examples, Dafny proof workspaces, and
pinned LemmaScript comparison snapshots.

## Build and verify

Compile the Swift packages from the repository root:

```sh
swift build --package-path examples
```

A Swift build checks the program, not its contracts. Running `lemmaswift check`
on the complete [`lemmaswift.toml`](lemmaswift.toml) workspace fails because three
legacy modules configure unsupported `textProfile` names (`utf8Bytes`, `unicodeNFC`,
`grapheme` — only `asciiNoCR` and `opaque` are supported) and
`Sources/LemmaSwiftKeyExamples/Inventory.swift` writes an unlabeled `Sku(1, 7)`
constructor in its `//@ ensures` clause instead of Swift's labeled
`Sku(vendor: 1, item: 7)`.

For a working first proof, run:

```sh
swift run --package-path tools lemmaswift check tools/fixtures/contracts.swift
```

See [the supported subset](../Docs/SUBSET.md),
[verification fixtures](../tools/fixtures/), the
[Proving Binary Search](../site/src/content/docs/tutorials/binary-search.md)
tutorial, and [`lemmaswift-showcase`](https://github.com/midspiral/lemmaswift-showcase)
for end-to-end verified Swift modules and tests.

## Contents

| Source directory | Examples |
| --- | --- |
| `Sources/LemmaSwiftExamples` | Arithmetic, array traversal, and append cases paired with LemmaScript |
| `Sources/LemmaSwiftTextExamples` | UTF-8 byte budgets; configures unsupported `textProfile = "utf8Bytes"` |
| `Sources/LemmaSwiftNFCExamples` | Canonical text and raw enums; configures unsupported `textProfile = "unicodeNFC"` (use `textProfile = "opaque"` for canonical NFC equality) |
| `Sources/LemmaSwiftGraphemeExamples` | Display budgets and initials; configures unsupported `textProfile = "grapheme"` |
| `Sources/LemmaSwiftKeyExamples` | Struct-keyed dictionaries (`[Sku: Int]`; dictionary types are supported, though `Inventory.swift` has a legacy unlabeled `Sku(1, 7)` spec call) |

The configuration selects `mathematical` integers. Proofs in this model do not
establish Swift overflow safety; use `swiftChecked` for that obligation.

[`Comparison/pairs.json`](Comparison/pairs.json) records revision-pinned
LemmaScript source and Dafny snapshots, identifier mappings, comparison
signatures, and a hand-written proof port. These are comparison data, not a
claim that every example verifies. See [the comparison guide](Comparison/README.md)
for the runnable paired-proof test and snapshot update rules.

Files under `Proofs` are additions-only workspaces. Keep generated `.dfy.gen`
files unchanged, and put authored proof additions in the matching `.dfy`.
Preserve those additions and source contracts when regenerating.
