# Diagnostic output

A failed CLI command exits with a nonzero status and writes an error to stderr.
The source of the error tells you which part of the pipeline stopped:

| Stage | What to check |
| --- | --- |
| Swift typecheck | Source legality, imports, SDK, and compiler arguments. Compiler diagnostics include source paths, line numbers, and carets. |
| LemmaSwift translation | Annotation placement, supported types/operations, and available compiler bindings. Diagnostics report `file:line:column: lemmaswift: <message>` when anchored to a syntax node, or `lemmaswift: <message>` for file/workspace-level errors. |
| Dafny verification | The generated contract or safety obligation that could not be proved. Configured checks map staging paths back to `proofRoot` and report the enclosing Swift declaration when available. |
| Proof workspace | Configuration, additions-only merge conflicts, or freshness drift. Preserve authored proof additions when resolving conflicts. |

For example, accessing a computed property that is not marked `//@ verify` produces:

```text
Sources/Core/Item.swift:12:14: lemmaswift: Member access requires a stored field or verified computed property
```

The current frontend does not promise stable numeric diagnostic codes.
Compiler and Dafny errors may be multiline; for unconfigured direct-file runs,
Dafny paths refer to temporary generated files rather than line numbers in the
original Swift source.

`extract` and `bindings` can help inspect annotations and compiler facts;
`gen` shows the translated Dafny. None of those commands proves the program.
Use `check` for verification and the [subset reference](SUBSET.md) to distinguish
an unsupported translation from a failed proof.
