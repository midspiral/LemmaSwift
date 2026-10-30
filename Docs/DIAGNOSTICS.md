# Diagnostic output

A failed CLI command exits with a nonzero status and writes an error to stderr.
The source of the error tells you which part of the pipeline stopped:

| Stage | What to check |
| --- | --- |
| Swift typecheck | Source legality, imports, SDK, and compiler arguments. Compiler diagnostics can include source paths, line numbers, and carets. |
| LemmaSwift translation | Annotation placement, supported types/operations, and available compiler bindings. Many errors are plain `lemmaswift: <message>` text without a source location. |
| Dafny verification | The generated contract or safety obligation that could not be proved. Dafny reports locations in the generated proof files. |
| Proof workspace | Configuration, additions-only merge conflicts, or freshness drift. Preserve authored proof additions when resolving conflicts. |

For example, asking for a stored-field read through a computed property produces:

```text
lemmaswift: Record access requires a compiler-bound stored field; computed properties are unsupported
```

The current frontend does not promise stable diagnostic codes or a source span
on every translation error. Compiler and Dafny errors may be multiline, and
paths can refer to temporary source/proof copies. Those generated locations
are not necessarily line numbers in the original Swift file.

`extract` and `bindings` can help inspect annotations and compiler facts;
`gen` shows the translated Dafny. None of those commands proves the program.
Use `check` for verification and the [subset reference](SUBSET.md) to distinguish
an unsupported translation from a failed proof.
