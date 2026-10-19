# LemmaSwift

Verify Swift functions with contracts written as `//@` comments. LemmaSwift uses
SwiftSyntax and SourceKit to translate supported Swift into
[Dafny](https://dafny.org); `lemmaswift check` asks Dafny to prove the contracts
and modeled safety obligations.

```swift
//@ verify
//@ requires value >= 0
//@ requires value <= 100
//@ ensures \result == value + 1
func increment(_ value: Int) -> Int {
  return value + 1
}
```

The current executable lives in `tools/`. See the
[verified subset](Docs/SUBSET.md) for the accepted source forms, not just the
capabilities of the backend.

## Install and try it

The package requires macOS 14 or later. The exercised setup is **arm64 macOS,
Xcode 26.5 / Apple Swift 6.3.2, and Dafny 4.11.0**. SwiftSyntax is pinned to
603.0.2; SourceKit must come from the selected Swift toolchain. The manifest's
`swift-tools-version: 6.1` is not a claim that Swift 6.1 has been validated.
Current verifier CI runs on macOS; Linux integration is unvalidated.

From a clone of this repository:

```sh
swift --version
swift build --package-path tools

# Install the pinned Dafny release and make it available to the CLI.
dafny_executable=$(./scripts/install-dafny.sh "$PWD/.cache/dafny")
export PATH="$(dirname "$dafny_executable"):$PATH"
dafny --version

tools/.build/debug/lemmaswift version
tools/.build/debug/lemmaswift check tools/fixtures/contracts.swift
```

The last command verifies a small checked-arithmetic fixture. A successful run
reports Dafny verification with zero errors. It does not modify the fixture or
the repository's proof workspaces. You can also save the example above as a
standalone `.swift` file and pass its path to `check`.

To use `lemmaswift` without its repository-relative path, add the directory
reported by `swift build --package-path tools --show-bin-path` to your `PATH`.

## What is supported?

- Selected free functions, including unconstrained generic parameters and calls
  to selected free functions.
- `Int`, `Bool`, restricted `String`, arrays, optionals, local stored structs,
  and enum associated values, including supported recursive value types.
- Arithmetic, branches, `while` loops, local mutation, and selected array
  operations. A small `contains(where:)` predicate subset is supported; this is
  not general closure or higher-order-function support.
- Preconditions, postconditions, assertions, invariants, termination measures,
  quantifiers, and selected `//@ pure` functions callable from contracts.

`Set`/`Dictionary`, raw enums, generic constraints, general method dispatch,
`for` loops, and general closures are not accepted by the current frontend.
The [subset reference](Docs/SUBSET.md) gives the limits of each supported feature
and links to its regression tests.

### What a proof means

| Entry point | Default integer model |
| --- | --- |
| Unconfigured single-file `gen` / `check` | `swiftChecked`: prove supported executable arithmetic stays within 64-bit Swift `Int`. |
| Configured module | `mathematical`: unbounded integer arithmetic; Swift overflow safety is not proved. |

A configured module can choose either model. Specification arithmetic is
mathematical in both. A successful check proves the translated contracts and
safety obligations for inputs satisfying the preconditions and model domains.
`//@ assume` adds a trusted premise; it is not proved. `gen` alone is not a proof.

The only frontend text profile is `asciiNoCR`: strings must contain ASCII
without carriage return. This is a proof-domain restriction, not a runtime check
inserted into Swift. Supported string operations include literals, equality,
and `[String].contains`; other text profiles and `Character` remain unsupported.

## Commands

| Command | Purpose |
| --- | --- |
| `lemmaswift check file.swift` | Translate and verify an unconfigured file, or its owning configured module. |
| `lemmaswift gen file.swift` | Print Dafny for an unconfigured file without proving it. |
| `lemmaswift extract file.swift` | Inspect selected functions and annotations as JSON. |
| `lemmaswift bindings file.swift [--module Name]` | Inspect Swift compiler bindings as JSON. |
| `lemmaswift check --config lemmaswift.toml` | Generate, merge proof additions, verify, and publish configured proof artifacts. |
| `lemmaswift regen --config lemmaswift.toml` | Generate and merge configured proofs without verifying them. |
| `lemmaswift freshness --config lemmaswift.toml` | Re-render and check the recorded proof workspace is current; does not run Dafny. |
| `lemmaswift proof-paths --config lemmaswift.toml` | List configured source-to-proof paths. |
| `lemmaswift help` / `version` | Show usage or the executable version. |

Unconfigured `gen` and `check` accept `--output new-file.dfy`; the file must not
already exist. Configured `check` accepts `--emit-only` and `--timeout seconds`.
See the [CLI reference](https://docs.lemmaswift.org/reference/cli/) for argument
placement and configuration discovery.

## Project configuration

Place `lemmaswift.toml` at your project root:

```toml
version = 1

[[modules]]
name = "Core"
sourceRoot = "Sources/Core"
proofRoot = "Proofs/Core"
integerModel = "swiftChecked"
textProfile = "asciiNoCR"
```

LemmaSwift typechecks the module's Swift sources and verifies selected
`//@ verify` functions. Use `sources` to select verification files and
`compilationSources` for additional source dependencies. External modules must
already be built; supply their compiler settings and tracked dependencies as
explained in [Compilation context](tools/README.md#compilation-context).

Configured proofs use `.dfy.gen` generated baselines, editable `.dfy` files for
proof additions, shared support, a Dafny project, and a freshness manifest.
Keep authored additions in `.dfy`; do not edit `.dfy.gen` or discard additions
to resolve a regeneration conflict.

The root `lemmaswift.toml` verifies the Wordle attempt-number rule and has a
real module/proof-preservation regression test. The full
[`examples/`](examples/README.md) corpus still includes historical unsupported
features and is **not** a working configured-verification quick start.

## Documentation and development

- [Tools guide](tools/README.md): implementation, compilation context, and tests.
- [Verified subset](Docs/SUBSET.md): current source-to-proof support.
- [Annotations](Docs/ANNOTATIONS.md): contract syntax and placement.
- [Codebase map](Docs/CODEBASE_MAP.md): source files and translation flow.
- [Diagnostics](Docs/DIAGNOSTICS.md): interpreting failures.

`tools/src/` contains the flat Swift implementation; `tools/fixtures/` contains
focused regression cases. `./tools/check.sh` builds and runs the current test
gate, including real Dafny proofs. It also requires Bash, jq, Node, and npm for
the paired LemmaScript tests. CI additionally builds `examples/` and the Wordle
app; a Swift build is not a proof of every example's contracts.

### Design and migration references

The [historical architecture](DESIGN.md) and
[historical semantic translation](Docs/SEMANTIC_TRANSLATION.md) describe the
previous verifier. The [generics](DESIGN_SWIFT_GENERICS.md),
[strings](DESIGN_SWIFT_STRINGS.md), [Hashable](DESIGN_SWIFT_HASHABLE.md), and
[generation](GEN.md) documents include proposals and historical/backend work.
They are not current feature lists; use [SUBSET.md](Docs/SUBSET.md) for that.
