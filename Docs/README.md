# LemmaSwift Documentation

`Docs/` contains the reference, semantics, design, and architecture documentation for the `lemmaswift` verification toolchain. For installation, quickstart commands, and `lemmaswift.toml` configuration, start with the root [`README.md`](../README.md). For the `tools/` SwiftPM package layout, compilation context settings, and shell test suites, see [`tools/README.md`](../tools/README.md).

## Documents

| Document | Scope |
| --- | --- |
| [`README.md`](README.md) | This documentation map and topic index. |
| [`GET_STARTED.md`](GET_STARTED.md) | Quickstart for setting up an iOS/Swift repo (`Core` / `App` split, `lemmaswift.toml`, `for-agents/` rules & skill, and verification loop). |
| [`SUBSET.md`](SUBSET.md) | Accepted Swift declarations, types, expressions, statements, contracts, and workspace features, along with explicit fail-closed boundaries. |
| [`ANNOTATIONS.md`](ANNOTATIONS.md) | `//@` directive placement rules, declaration and loop/statement contracts, specification expressions, `//@ pure` functions, and Dafny proof patterns. |
| [`SEMANTICS.md`](SEMANTICS.md) | The formal proof claim, verification modes and value domains, representation invariants, operational lowering semantics, proof integrity and audit gate, and trusted computing base boundaries. |
| [`DESIGN.md`](DESIGN.md) | How each subsystem is modeled and why it is sound: compiler-backed bindings and specs, value semantics and initializers, checked integers and slices, strings and indices, structural equality and collections, generics, error handling, external boundaries, zero-axiom builtins, and proof workspaces. |
| [`ARCHITECTURE.md`](ARCHITECTURE.md) | System boundaries (`swiftc`/SourceKit, `tools/src/` layers, Dafny/`dafny audit`), end-to-end translation pipeline, file-by-file codebase map, diagnostics guide, and build/test reference. |
| [`../README.md`](../README.md) | Project overview, installation, CLI command summary, and `lemmaswift.toml` quickstart. |
| [`../tools/README.md`](../tools/README.md) | `tools/` package overview, `compilationSources` / `stubModules` / `compilerArguments` configuration, differential conformance testing, and suite execution. |
| [`../for-agents/README.md`](../for-agents/README.md) | Drop-in `AGENTS.md` rules and bundled `lemmaswift` skill for coding agents. |

## Topic Guide

- **Getting started and CLI usage**
  - End-to-end iOS/Swift repo setup and coding-agent rules: [`GET_STARTED.md`](GET_STARTED.md), [`../for-agents/README.md`](../for-agents/README.md)
  - Building `lemmaswift` and installing Dafny 4.11.0: [`../README.md#install-and-try-it`](../README.md#install-and-try-it)
  - Direct-file vs. configured-workspace commands: [`../README.md#commands`](../README.md#commands)
  - `lemmaswift.toml` modules and compilation context: [`../README.md#project-configuration`](../README.md#project-configuration), [`../tools/README.md#compilation-context`](../tools/README.md#compilation-context)
- **Writing verified Swift and contracts**
  - Supported declarations, value types, structs, and enums: [`SUBSET.md#declarations-and-calls`](SUBSET.md#declarations-and-calls), [`SUBSET.md#types`](SUBSET.md#types), [`SUBSET.md#stored-structs-and-value-methods`](SUBSET.md#stored-structs-and-value-methods), [`SUBSET.md#enums-and-pattern-matching`](SUBSET.md#enums-and-pattern-matching)
  - Expressions, statements, collection closures, integers, and strings: [`SUBSET.md#expressions-and-statements`](SUBSET.md#expressions-and-statements), [`SUBSET.md#pure-inline-collection-closures`](SUBSET.md#pure-inline-collection-closures), [`SUBSET.md#integer-model`](SUBSET.md#integer-model), [`SUBSET.md#strings`](SUBSET.md#strings)
  - `//@` directive placement and contract syntax: [`ANNOTATIONS.md#placement-rules`](ANNOTATIONS.md#placement-rules), [`ANNOTATIONS.md#declaration-directives`](ANNOTATIONS.md#declaration-directives), [`ANNOTATIONS.md#loop-and-statement-directives`](ANNOTATIONS.md#loop-and-statement-directives), [`ANNOTATIONS.md#specification-expressions`](ANNOTATIONS.md#specification-expressions)
  - `//@ pure` functions, loop invariants, and helper lemmas: [`ANNOTATIONS.md#pure-functions-and-proof-patterns`](ANNOTATIONS.md#pure-functions-and-proof-patterns), [`SUBSET.md#contracts-ghost-state-and-workspaces`](SUBSET.md#contracts-ghost-state-and-workspaces)
- **Proof meaning, soundness, and trust boundaries**
  - What a passing `lemmaswift check` proves: [`SEMANTICS.md#the-proof-claim`](SEMANTICS.md#the-proof-claim)
  - `swiftChecked` vs. `mathematical` integers and `asciiNoCR` vs. `opaque` strings: [`SEMANTICS.md#verification-modes-and-value-domains`](SEMANTICS.md#verification-modes-and-value-domains)
  - Representation invariants and lowering rules: [`SEMANTICS.md#representation-invariants`](SEMANTICS.md#representation-invariants), [`SEMANTICS.md#operational-lowering-semantics`](SEMANTICS.md#operational-lowering-semantics)
  - Additions-only `.dfy` verification, `dafny audit`, and TCB boundaries: [`SEMANTICS.md#proof-integrity-and-audit-gate`](SEMANTICS.md#proof-integrity-and-audit-gate), [`SEMANTICS.md#trusted-computing-base-and-boundaries`](SEMANTICS.md#trusted-computing-base-and-boundaries)
- **Subsystem design**
  - Compiler-paired SourceKit session and shadow specification helpers: [`DESIGN.md#compiler-backed-frontend-and-specifications`](DESIGN.md#compiler-backed-frontend-and-specifications)
  - Value datatypes, `mutating` methods, and per-field initializers: [`DESIGN.md#value-semantics-and-initializers`](DESIGN.md#value-semantics-and-initializers)
  - Checked integers, pure-arithmetic bitwise ops, `Foundation.Data`, and `ArraySlice`: [`DESIGN.md#checked-integers-bitwise-operations-and-slices`](DESIGN.md#checked-integers-bitwise-operations-and-slices)
  - Text profiles (`opaque`, `asciiNoCR`) and `String.Index` provenance: [`DESIGN.md#strings-and-string-indices`](DESIGN.md#strings-and-string-indices)
  - SILGen structural `Equatable`/`Hashable` gate, collections, and closures: [`DESIGN.md#equality-hashing-collections-and-closures`](DESIGN.md#equality-hashing-collections-and-closures)
  - Generics, extensions, and typed/untyped `throws`: [`DESIGN.md#generics-and-extensions`](DESIGN.md#generics-and-extensions), [`DESIGN.md#error-handling`](DESIGN.md#error-handling)
  - `//@ extern`, `//@ extern opaque(...)`, `stubModules`, and zero-axiom builtins: [`DESIGN.md#external-boundaries-opaque-types-and-stub-modules`](DESIGN.md#external-boundaries-opaque-types-and-stub-modules), [`DESIGN.md#builtin-modeling-and-zero-hidden-axioms`](DESIGN.md#builtin-modeling-and-zero-hidden-axioms)
  - Proof merging, freshness manifests, and audit reconciliation: [`DESIGN.md#workspaces-proof-merging-and-audit-reconciliation`](DESIGN.md#workspaces-proof-merging-and-audit-reconciliation)
- **Codebase architecture, diagnostics, and tests**
  - System boundaries and 5-stage pipeline: [`ARCHITECTURE.md#system-boundaries`](ARCHITECTURE.md#system-boundaries), [`ARCHITECTURE.md#pipeline`](ARCHITECTURE.md#pipeline)
  - File-by-file map of `tools/src/`: [`ARCHITECTURE.md#codebase-map`](ARCHITECTURE.md#codebase-map)
  - Reading Swift, frontend, and staged Dafny diagnostics: [`ARCHITECTURE.md#diagnostics`](ARCHITECTURE.md#diagnostics)
  - Building `tools/` and running `./tools/check.sh`: [`ARCHITECTURE.md#building-and-testing`](ARCHITECTURE.md#building-and-testing), [`SUBSET.md#evidence-and-environment`](SUBSET.md#evidence-and-environment)
