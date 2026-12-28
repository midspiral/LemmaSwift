# Diagnostic output

A failed CLI command exits with a nonzero status and writes an error to stderr.
The source of the error tells you which part of the pipeline stopped:

| Stage | What to check |
| --- | --- |
| Swift typecheck | Source legality, imports, SDK, and compiler arguments. Compiler diagnostics include source paths, line numbers, and carets. |
| LemmaSwift translation | Annotation placement, supported types/operations, and available compiler bindings. Diagnostics report `lemmaswift: <file>:<line>:<column>: <message>` when anchored to a syntax node, or `lemmaswift: <message>` for file/workspace-level errors. |
| Dafny verification | The generated contract or safety obligation that could not be proved. Configured checks map staging paths back to `proofRoot`, tag unwritten staged files with `[staged, not written to disk; Swift: <owner>]`, inline the failing staged Dafny line, leave on-disk proof files untouched, and point to `lemmaswift check --emit-only` (or `lemmaswift regen`) when you want to inspect or add proof hints. |
| Proof workspace | Configuration, additions-only merge conflicts (naming the conflicting proof file), or freshness drift. Preserve authored proof additions when resolving conflicts. |

For example, accessing a computed property that is not marked `//@ verify` produces:

```text
lemmaswift: Sources/Core/Item.swift:12:14: Member access requires a stored field or verified computed property
```

And a failed configured verification (such as a 64-bit overflow obligation in `swiftChecked` mode) produces:

```text
lemmaswift: Dafny rejected module 'SearchCore':
Proofs/SearchCore/BinarySearch.dfy(30,40): Error: assertion might not hold [staged, not written to disk; Swift: binarySearch]
    > 30 | assert -9223372036854775808 <= tmp3 <= 9223372036854775807;
...
Note: on-disk proof files under 'Proofs/SearchCore' were not updated because verification failed; run 'lemmaswift check --emit-only' (or 'lemmaswift regen') to write the updated .dfy files before inspecting or editing proof hints.
```

The current frontend does not promise stable numeric diagnostic codes.
Compiler and Dafny errors may be multiline; for unconfigured direct-file runs,
Dafny paths refer to temporary generated files rather than line numbers in the
original Swift source.

`extract` and `bindings` can help inspect annotations and compiler facts;
`gen` shows the translated Dafny. None of those commands proves the program.
Use `check` for verification and the [subset reference](SUBSET.md) to distinguish
an unsupported translation from a failed proof.
