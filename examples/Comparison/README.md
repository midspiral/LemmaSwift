# LemmaScript comparisons

This directory holds pinned comparison data for the Swift examples.
[`pairs.json`](pairs.json) identifies the LemmaScript repository and revision,
source and Dafny snapshot paths, SHA-256 hashes, identifier mappings, known
differences, and normalized comparison signatures. The files under `LemmaScript/`
are the referenced snapshots.

The manifest's `proofPorts` entry records the marked proof block in
[`IsSorted.dfy`](../Proofs/LemmaSwiftExamples/IsSorted.dfy), its upstream
declaration, hash, and identifier mapping. A mapping changes identifier tokens,
not expressions, contracts, control flow, or types.

These records let a reviewer compare programs and proofs. They do not establish
that the current frontend accepts every example or reproduces every snapshot.
See [the examples guide](../README.md) for configuration limits.

## Run the paired proofs

From the repository root:

```sh
./tools/test-pairs.sh
```

The test uses [`paired.swift`](../../tools/fixtures/paired.swift) and
[`paired.ts`](../../tools/fixtures/paired.ts). It verifies magnitude, generic
array head and length, and bounded increment, then checks that both tools reject
an incorrect increment implementation with the contract unchanged.

The runner requires Swift, Dafny, Node.js, and npm. It installs LemmaScript
`0.6.1` in a temporary directory; `LSC` can select another executable.
`LEMMASWIFT` can select a built Swift verifier. Each tool retains its own
language model; the generated Dafny need not be identical.

## Specification parser corpus

[`spec-language-conformance.json`](spec-language-conformance.json) contains
accepted and rejected expressions with tool-neutral expected syntax trees.
To check the LemmaScript parser against these cases, use a built LemmaScript
checkout containing `tools/dist/specparser.js`:

```sh
LEMMASCRIPT=/path/to/LemmaScript node scripts/check-spec-language-conformance.mjs
```

Run this command from the repository root. The script defaults to a sibling
`../LemmaScript` checkout and skips cases whose `implementations` list excludes
LemmaScript. This parser check is separate from the paired verification test.

## Update comparison data

Regenerate a snapshot in LemmaScript, copy the exact source and `.dfy.gen`,
and update the pinned revision and hashes. Review any differences before
updating the recorded comparison signatures. Do not hand-edit snapshots or
erase semantic differences through identifier mapping. Preserve authored proof
additions when updating the Swift workspaces.
