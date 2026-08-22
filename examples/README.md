# LemmaSwift examples

Small, standalone examples of the Swift subset LemmaSwift verifies. This corpus is deliberately
separate from the Wordle app: each file isolates one translation or proof technique and keeps its
generated Dafny close enough to inspect as part of emitter development.

The initial examples are adapted from the language-neutral cases in LemmaScript. They use ordinary
Swift structure rather than preserving TypeScript syntax, and TypeScript-specific cases such as
narrowing, structural unions, JavaScript coercions, and real-valued `number` division are omitted.

From the repository root:

```sh
swift build --package-path examples
toolchain/.build/debug/lemmaswift check --config examples/lemmaswift.toml
```

`Sources/LemmaSwiftExamples` is the program source. Files below `Proofs` are generated as
additions-only proof workspaces: do not edit `.dfy.gen`; place any necessary proof additions in the
matching `.dfy` file.
