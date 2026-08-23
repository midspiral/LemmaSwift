# LemmaScript comparison baseline

[`pairs.json`](pairs.json) pairs every standalone LemmaSwift example with the LemmaScript source
and generated Dafny that serve as its alignment reference. The files under `LemmaScript/` are exact
snapshots from the repository and revision recorded in the manifest; keeping them here makes the
comparison corpus reproducible without a sibling checkout.

Each pair records its mechanical identifier mapping and known semantic or control-flow
differences. Those differences are evidence for later translation work, not permission for a
normalizer to erase arbitrary drift.

`everyExampleHasAPinnedLemmaScriptPair` enforces that:

- every Swift source and generated `.dfy.gen` appears exactly once;
- every referenced file exists;
- pair identifiers and mappings are unambiguous; and
- every LemmaScript snapshot matches its recorded SHA-256.

Do not hand-edit a LemmaScript snapshot. To advance the baseline, regenerate it in LemmaScript,
copy the exact source and `.dfy.gen`, update the pinned revision and hashes, and review the
resulting comparison drift.
