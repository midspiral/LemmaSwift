# Diagnostic output format

Every diagnostic that knows its source position renders as one line in the compiler-standard
form:

```text
<file>:<line>:<column>: <code>: <message>
```

`sources/Core/Rules.swift:14:9: semantic.call.unknown: 'helper' is not a verified function in
this compilation.` — the `file:line:column:` prefix is the convention editors, IDEs, and CI
log viewers hyperlink; what follows is LemmaSwift's stable diagnostic code and its message.
A diagnostic with no source position renders as `<code>: <message>` — never with a phantom
location.

The rules behind the format:

- **Positions are 1-based**; columns count UTF-8 bytes, matching swift-syntax's own
  convention.
- **One renderer.** Everything prints through `CompilerDiagnostic.consoleDescription`, so a
  diagnostic that carries a span can never be displayed without it. Renderers must not
  re-derive the line format.
- **Annotation errors point inside the annotation.** A malformed specification expression is
  pinpointed at the failing byte within the `//@` line — the annotation parser reports its
  offset within the argument, the argument's own offset within the line is added, and the
  frontend re-anchors the comment's span — so `//@ ensures \result >=` reports the column
  where the missing operand belongs, not the start of the comment.

This format is a **contract shared with LemmaScript's toolchain**, not a local convenience:
both toolchains parse the same annotation shapes with specification offsets relative to the
annotation text, and the same two rules — the one-line format above, and "the collector that
owns the directive converts relative offsets to file positions when it builds the
diagnostic" — apply verbatim there. LemmaScript's extractor already records per-node lines;
adopting the contract is threading them into its errors.
