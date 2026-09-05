---
title: "CLI reference (lemmaswift)"
description: "Commands, options, configuration discovery, module selection, generation, verification, and freshness."
---

The `lemmaswift` executable is the composition root for extraction, proof generation, verification,
and freshness.

```text
lemmaswift extract [options] <file-or-directory> ...
lemmaswift info [options] <file-or-directory> ...
lemmaswift proof-paths [options] <file-or-directory> ...
lemmaswift check [options] [file] ...
lemmaswift regen [options] [file] ...
lemmaswift freshness [options]
lemmaswift version
```

## Commands

| Command | What it does |
|---|---|
| `extract` | Parses Swift and writes the complete Raw IR bundle as JSON to stdout. |
| `info` | Writes annotation, contract, and diagnostic summaries as JSON to stdout. |
| `proof-paths` | Reports source-to-proof path mappings as JSON; requires configuration. |
| `check` | Regenerates the selected module proof workspaces and runs Dafny once per module. |
| `regen` | Regenerates proof workspaces without invoking Dafny. |
| `freshness` | Checks committed proof and manifest hashes without rendering or proving. |
| `version` | Prints the LemmaSwift version, Raw IR schema, and pinned Dafny target. |
| `help`, `--help`, `-h` | Prints built-in usage. |

`extract` and `info` still print inspectable JSON when malformed annotations make them exit
nonzero. Unknown commands and options fail rather than being ignored.

## Options

| Option | Meaning |
|---|---|
| `--config <path>` | Use an explicit `lemmaswift.toml` instead of nearest-ancestor discovery. |
| `--module <name>` | Supply a module name when extraction runs without configuration. |
| `--compact` | Emit compact JSON instead of the default pretty JSON. |
| `--emit-only` | With `check`, generate proofs but do not invoke Dafny. |
| `--timeout <seconds>` | Set a positive Dafny timeout for `check`. |
| `--dafny-arg <argument>` | Pass one argument through to Dafny; repeat to preserve multiple arguments in order. |

Options use a separate following value where one is required. A token beginning with `-` that is
not listed above is an error.

## Inputs and module selection

An explicit `--config` wins. Otherwise LemmaSwift searches upward from the working directory for
`lemmaswift.toml`. Explicit file/directory arguments win over the configured default paths.

With no explicit paths, configured module source roots—or their exact `sources` selections—become
the inputs. Naming a source for `check` selects its whole owning module; it does not shrink semantic
resolution or Dafny inputs to one file.

`check`, `regen`, `freshness`, and `proof-paths` require configuration. `extract` and `info` can run
without it when paths are supplied, with `--module` available as a fallback name.

## Generation and proof ownership

`check` and `regen` write:

- one generated-only `__LemmaSwiftSupport.dfy` per module;
- one `.dfy.gen` baseline and additions-only `.dfy` proof per owning Swift source;
- one explicit-input `dfyconfig.toml` per module; and
- `proof-manifest.json`, which records source, dependency, model, profile, generated, and proof
  freshness inputs.

Do not edit `.dfy.gen`. Put proof additions in `.dfy`, then use `regen` after Swift changes.

## Exit behavior

Successful commands exit zero. Usage errors, malformed selected input, stale proofs, generation
failures, timeouts, unfilled proof slots, and unproved Dafny obligations exit nonzero. Dafny's own
verification transcript is passed through so the original obligation remains visible.

## Next

- [Installation](/installation/) — build the CLI
- [How the loop works](/how-the-loop-works/) — understand the generated/manual proof pair
- [Diagnostic output](/diagnostics/) — source locations and stable message shape
