# LemmaScript comparison baseline

This is the historical example-comparison corpus. The named tests and naming
rules below describe the previous verifier, not the current flat frontend.
The current paired verification gate is
[`tools/test-pairs.sh`](../../tools/test-pairs.sh), using
[`tools/fixtures/paired.swift`](../../tools/fixtures/paired.swift) and its
TypeScript counterpart. Preserve the snapshots here while the larger corpus
is ported; see [the examples status](../README.md).

[`pairs.json`](pairs.json) pairs every standalone LemmaSwift example with the LemmaScript source
and generated Dafny that serve as its alignment reference. The files under `LemmaScript/` are exact
snapshots from the repository and revision recorded in the manifest; keeping them here makes the
comparison corpus reproducible without a sibling checkout.

Normalized Dafny is computed in memory and is never checked in as another set of files. The only
additional cross-repository text is the hand-written proof block whose portability is itself under
test; the upstream hand-written `.dfy` is not copied as a snapshot.

Each pair records its mechanical identifier mapping and known semantic or control-flow
differences. Those differences are evidence for later translation work, not permission for a
normalizer to erase arbitrary drift.

## Mechanical identifier mapping

A proof port applies this mapping only to complete Dafny identifier tokens:

1. LemmaSwift turns a Swift qualified callable name into Dafny by replacing `.` with `_`.
   `Rules.maximum` therefore becomes `Rules_maximum`. The pair's `identifierMap` then gives the
   corresponding LemmaScript callable token.
2. Parameters, locals, and quantifier binders retain their source leaf name unless an explicit
   pair mapping names them. A qualified manifest entry such as `maximum.values` means the leaf
   token `values`; qualification documents which binding is intended and does not trigger a text
   substitution inside larger identifiers.
3. A method result is `res`, freshened with trailing apostrophes only when a source or referenced
   name would collide. In a function or companion lemma, `\result` is the callable's
   self-application, matching LemmaScript.
4. A pure-function companion is `<DafnyCallable>_ensures`, freshened with trailing apostrophes
   away from all source callables and datatypes. Shared helpers (`Option`, `JSTruncDiv`, `JSRem`)
   keep their LemmaScript names and need no mapping.
5. LemmaSwift's file-module wrapper and its two-space indentation are workspace structure, not
   proof identifiers. They are the only structural wrapper difference ignored by comparison.

No expression, clause, control-flow, or type rewrite is part of an identifier mapping. If a proof
needs such an edit, it is recorded as a reviewed semantic difference rather than described as a
mechanical port.

The top-level `proofPorts` entries record an upstream proof path, declaration, block SHA-256,
destination workspace, mechanical identifier mapping, and reviewed differences. The initial
`distinct-sequence-bound` fixture needs no identifier changes. Its markers delimit the exact
ported block inside `IsSorted.dfy` without changing `IsSorted.dfy.gen`.

`everyExampleHasAPinnedLemmaScriptPair` enforces that:

- every Swift source and generated `.dfy.gen` appears exactly once;
- every referenced file exists;
- pair identifiers and mappings are unambiguous; and
- every LemmaScript snapshot matches its recorded SHA-256.

`normalizedDafnyPairsMatchReviewedGoldenSignatures` then removes only the leading generated
comments, LemmaSwift's file-module wrapper, inter-token whitespace, and the identifier spellings
listed by the pair. It records a combined SHA-256, both token counts, and token edit distance in
`pairs.json`. Explicit types, parentheses, contracts, declaration order, and control flow remain
in the comparison. Any such drift fails the test and requires review.

`portedLemmaScriptProofAdditionIsExactAndAdditionsOnly` extracts each marked proof block, checks
its recorded digest, confirms it is absent from generated output, and applies the workspace's
additions-only validator. The normal example verification then asks Dafny to prove the port along
with the generated program.

## Shared specification-language corpus

[`spec-language-conformance.json`](spec-language-conformance.json) records accepted and rejected
expressions together with a tool-neutral canonical syntax tree. LemmaSwift runs it in the Swift
test suite. With a built sibling LemmaScript checkout at `../LemmaScript` (or `LEMMASCRIPT` set to
another checkout), run:

```sh
node scripts/check-spec-language-conformance.mjs
```

from the LemmaSwift repository root. The script runs LemmaScript's parser against the same cases.
Cases carrying an `implementations` list are deliberate surface extensions rather than falsely
claimed shared syntax; all unlabeled cases must agree in both parsers.

Do not hand-edit a LemmaScript snapshot. To advance the baseline, regenerate it in LemmaScript,
copy the exact source and `.dfy.gen`, update the pinned revision and hashes, and review the
resulting comparison drift. When LemmaSwift generation intentionally changes, review that drift
and update only the compact normalized signature and metrics.
