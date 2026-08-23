# LemmaScript comparison baseline

[`pairs.json`](pairs.json) pairs every standalone LemmaSwift example with the LemmaScript source
and generated Dafny that serve as its alignment reference. The files under `LemmaScript/` are exact
snapshots from the repository and revision recorded in the manifest; keeping them here makes the
comparison corpus reproducible without a sibling checkout.

Those snapshots are the only copied cross-repository artifacts. Normalized Dafny is computed in
memory and is never checked in as another set of files.

Each pair records its mechanical identifier mapping and known semantic or control-flow
differences. Those differences are evidence for later translation work, not permission for a
normalizer to erase arbitrary drift.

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

Do not hand-edit a LemmaScript snapshot. To advance the baseline, regenerate it in LemmaScript,
copy the exact source and `.dfy.gen`, update the pinned revision and hashes, and review the
resulting comparison drift. When LemmaSwift generation intentionally changes, review that drift
and update only the compact normalized signature and metrics.
