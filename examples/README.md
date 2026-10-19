# Historical LemmaSwift example corpus

These sources and authored proofs are a migration/reference corpus, not the
current frontend's acceptance tests. The Swift package builds, but the complete
`examples/lemmaswift.toml` verification workspace is not yet ported: it selects
`utf8Bytes`, `unicodeNFC`, `grapheme`, and keyed-collection examples that the
current frontend rejects. Do not discard proof additions to make regeneration
succeed.

For a working first proof, run from the repository root:

```sh
swift run --package-path tools lemmaswift check tools/fixtures/contracts.swift
```

See [the current subset](../Docs/SUBSET.md) and
[tools fixtures](../tools/fixtures/) for current verification coverage. The
description below records the historical corpus and its comparison baselines.

Small, standalone examples written for the previous verifier. This corpus is deliberately
separate from the Wordle app: each file isolates one translation or proof technique and keeps its
generated Dafny close enough to inspect as part of emitter development.

The initial examples are adapted from the language-neutral cases in LemmaScript. They use ordinary
Swift structure rather than preserving TypeScript syntax, and TypeScript-specific cases such as
narrowing, structural unions, JavaScript coercions, and real-valued `number` division are omitted.
The workspace explicitly selects the default `mathematical` integer model so ordinary arithmetic
and append stay close to the corresponding LemmaScript Dafny. This profile does not prove Swift
overflow safety; see the repository README for the exact claim and the `swiftChecked` alternative.

[`Comparison/pairs.json`](Comparison/pairs.json) makes that relationship concrete. Every Swift
source and generated proof is paired with exact, revision-pinned LemmaScript source and Dafny
snapshots. The manifest also records identifier mappings and known differences, including the
`AppendOne.swift` pairing with LemmaScript's record-wrapped `nestedPush` append case. See
[`Comparison/README.md`](Comparison/README.md) for the update rules.
Normalized goldens are compact signatures in that manifest, not another copy of either output.
The same manifest records a zero-renaming hand-proof port from LemmaScript's `toposort.dfy` into
the `IsSorted.dfy` additions-only workspace. Only the proof block under test is ported; the
upstream hand-written `.dfy` is not copied into another snapshot tree.

To compile the Swift examples (this does not verify their contracts), run from
the repository root:

```sh
swift build --package-path examples
```

`Sources/LemmaSwiftExamples` is the program source, each file paired with a LemmaScript case;
`Sources/LemmaSwiftTextExamples`, `Sources/LemmaSwiftNFCExamples`, and
`Sources/LemmaSwiftGraphemeExamples` select the `utf8Bytes`, `unicodeNFC`, and `grapheme` text
profiles. These were exercised by the previous verifier's regeneration gate (the NFC
and grapheme modules also carry a String raw enum, interpolation, and Character slicing); and
`Sources/LemmaSwiftKeyExamples` holds struct-keyed collections, which have no LemmaScript
counterpart. Files below `Proofs` are generated as
additions-only proof workspaces: do not edit `.dfy.gen`; place any necessary proof additions in the
matching `.dfy` file.
