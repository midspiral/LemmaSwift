---
title: "CLI reference (lemmaswift)"
description: "Current direct-file and configured-workspace commands, options, and proof ownership."
---

The executable is built from `tools/`. Use `lemmaswift help` for its built-in usage.

## Direct-file commands

```text
lemmaswift bindings <source.swift> [--module <name>]
lemmaswift extract <source.swift>
lemmaswift gen <source.swift> [--output <generated.dfy>]
lemmaswift check <source.swift> [--output <generated.dfy>]
lemmaswift version
```

| Command | What it does |
|---|---|
| `bindings` | Queries compiler-resolved declarations and references and prints JSON. |
| `extract` | Prints selected functions, initializers, and computed properties (names, optional enclosing `owner`, syntax, and contract annotations) as JSON (`functions`, `initializers`, `computedProperties`); it does not prove them. |
| `gen` | Translates one Swift file and prints Dafny, or writes it to `--output`. |
| `check` | Translates one Swift file and runs Dafny; writes `--output` only after successful verification. |
| `version`, `--version` | Prints the CLI version string, currently `lemmaswift 0.1.0`. |
| `help`, `--help`, `-h` | Prints usage. Invoking the CLI without a command also prints usage. |

Direct-file commands take exactly one Swift source, not a directory. Their source path comes
before the optional flag. `--module` belongs only to `bindings` and defaults to `LemmaSwiftInput`.
`--output` belongs to direct-file `gen` and `check`: it must name a separate, new `.dfy` file, and
existing files are never overwritten. Without it, `gen` prints Dafny and `check` prints the prover
transcript without retaining a proof file.

Direct-file translation uses `swiftChecked` integers and `asciiNoCR` text. Direct-file `check`
uses `LEMMASWIFT_DAFNY` when set (otherwise `dafny` on `PATH`) and passes a 30-second verification
time limit.

## Configured-workspace commands

```text
lemmaswift check [--config <lemmaswift.toml>] [--emit-only] [--timeout <seconds>] [source-or-directory ...]
lemmaswift gen [--config <lemmaswift.toml>] [source-or-directory ...]
lemmaswift regen [--config <lemmaswift.toml>] [source-or-directory ...]
lemmaswift freshness [--config <lemmaswift.toml>] [source-or-directory ...]
lemmaswift proof-paths [--config <lemmaswift.toml>] [source-or-directory ...]
```

| Command | What it does |
|---|---|
| `check` | Plans and merges module artifacts, verifies them, then writes the successful update. |
| `gen`, `regen` | Writes the planned and merged proof workspace without invoking Dafny. |
| `check --config <path> --emit-only` | Generates and merges without verification, like `regen`. |
| `freshness` | Typechecks and re-renders Swift, then checks recorded artifacts and manifest without writing or proving. |
| `proof-paths` | Prints configured source-to-proof mappings as JSON; this is not a verification result. |

`--timeout` takes positive seconds and controls configured `check`'s Dafny verification time limit;
the default is 120. Workspace checks use `LEMMASWIFT_DAFNY` when set, otherwise `dafny` on `PATH`.
Use Dafny 4.11.0, as in CI; the CLI does not enforce the installed version.

Unknown commands and options fail.

### Choosing direct-file or workspace mode

`extract` and `bindings` always operate on one file. `regen`, `freshness`, and `proof-paths` always
require configuration. For `gen` and `check`:

- An explicit `--config`, or no arguments, selects workspace mode.
- A source path owned by a nearby `lemmaswift.toml` selects its whole module, unless `--output`
  requests direct-file mode.
- Otherwise the command uses direct-file mode.

Use `--config` explicitly when passing workspace flags before a source path. Configuration is
discovered upward from the first supplied path, then from the working directory if none is found;
an explicit `--config` takes precedence. With no paths, all configured modules are selected.

Paths select whole owning modules, not individual proof declarations. A containing directory can
select multiple modules. For that case, `--config` makes the workspace dispatch explicit.

## Configuration

```toml
version = 1

[[modules]]
name = "Core"
sourceRoot = "Sources/Core"
proofRoot = "Proofs/Core"
integerModel = "swiftChecked"
textProfile = "asciiNoCR"
```

Paths in configuration are relative to the configuration file. Module names and proof roots must be
unique; multiple modules may share a `sourceRoot` when their explicit `sources` sets are pairwise
disjoint. A proof root must not overlap any configured `sources` or `compilationSources`. The parser supports this limited TOML surface: `version`, module tables, quoted strings, and
single- or multi-line arrays. Unknown and duplicate keys are errors.

| Module key | Meaning |
|---|---|
| `name`, `sourceRoot`, `proofRoot` | Required module name, Swift source directory, and proof output directory. |
| `integerModel` | `swiftChecked` (default, 64-bit `Int` bounds and overflow obligations) or `mathematical` (unbounded `Int`). |
| `textProfile` | `asciiNoCR` (default) or `opaque` (canonical Unicode equality/membership with zero caller premise). Other profile names are rejected fail-closed. |
| `proofFiles` | Optional array of relative `.dfy` files inside `proofRoot` for standalone authored lemmas/theorems included in `dfyconfig.toml`, `check`, and `freshness`. |
| `sources` | Optional nonempty array of files or subdirectories within `sourceRoot` whose annotations are selected. Defaults to all Swift sources under the root. |
| `compilationSources` | Optional source selection providing compiler context; must include every verification source. Defaults to `sources`, or the whole root when both are absent. |
| `stubModules` | Optional array of `"ModuleName:relative/path/Stub.swift"` entries for unreached third-party imports, compiled into isolated `.swiftmodule`s with fail-closed isolation guardrails and hashed in `proof-manifest.json`. |
| `compilerArguments` | Optional array of supported Swift compiler arguments for the module's real build context. |
| `dependencies` | Optional array of additional compilation-input files or directories to hash for freshness. |

Compiler arguments, compiler identity, and tracked dependency content are included in the workspace
manifest. Non-selected compilation sources provide compiler bindings and value types; their
annotations are not verification instructions for that run.

## Generated files and proof ownership

Workspace generation writes:

- a `.dfy.gen` baseline and additions-only `.dfy` proof for each source with selected functions;
- a shared `__LemmaSwiftSupport.dfy.gen` / `__LemmaSwiftSupport.dfy` pair;
- an explicit-input `dfyconfig.toml` per module; and
- `proof-manifest.json` under the common proof parent, or the configuration directory when needed.

Never edit `.dfy.gen`. Add proof material on separate lines in `.dfy`; do not change, remove, or
reorder generated lines. `regen` and configured `check` preserve additions with a three-way merge
and refuse conflicts. The additions-only gate lexes Dafny (including nested `/* ... */` comments)
and verifies every generated line token-for-token, rejecting bypass constructs such as `assume`,
`expect`, `{:axiom}`, or `{:verify false}` on added lines and reconciling `dafny audit` output
against explicit Swift trust directives. Review authored `.dfy` additions against their `.dfy.gen`
baselines in code review alongside these automated checks; see
[Proof integrity and audit gate](/semantics/#proof-integrity-and-audit-gate).

## Exit behavior

Success exits zero. Invalid commands, malformed inputs, unsupported syntax, stale workspaces,
merge conflicts, and failed Dafny verification exit nonzero. Errors are printed to stderr with a
`lemmaswift:` prefix; compiler and Dafny details are included where available. See
[Diagnostics](/architecture/#diagnostics).

## Next

- [Installation](/installation/) — build the current CLI
- [How the loop works](/how-the-loop-works/) — understand the generated/manual proof pair
- [Architecture](/architecture/) — implementation, pipeline, diagnostics, and test locations
