# LemmaSwift examples

This directory contains annotated Swift examples, Dafny proof workspaces, and
pinned LemmaScript comparison snapshots.

## Build and verify

Compile the Swift packages from the repository root:

```sh
swift build --package-path examples
```

A Swift build checks the program, not its contracts. The complete
[`lemmaswift.toml`](lemmaswift.toml) workspace cannot be verified by the current
frontend: it selects unsupported text profiles and dictionary operations.

For a working first proof, run:

```sh
swift run --package-path tools lemmaswift check tools/fixtures/contracts.swift
```

See [the supported subset](../Docs/SUBSET.md) and
[verification fixtures](../tools/fixtures/) for supported operations and their
tests.

## Contents

| Source directory | Examples |
| --- | --- |
| `Sources/LemmaSwiftExamples` | Arithmetic, array traversal, and append cases paired with LemmaScript |
| `Sources/LemmaSwiftTextExamples` | UTF-8 byte budgets; selects unmigrated `utf8Bytes` |
| `Sources/LemmaSwiftNFCExamples` | Canonical text and raw enums; selects unmigrated `unicodeNFC` (see `textProfile = "opaque"` for canonical NFC equality) |
| `Sources/LemmaSwiftGraphemeExamples` | Display budgets and initials; selects unmigrated `grapheme` |
| `Sources/LemmaSwiftKeyExamples` | Struct-keyed dictionaries (`[Sku: Int]`), supported by the Value-Semantics Core |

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
