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

- Selected free functions, `struct`/`enum` instance, `static`, and `mutating`
  methods, verified computed properties (`//@ verify` on getters), and
  `//@ extern` trusted boundaries.
- `Int`, `UInt8` (checked unsigned byte `0...255`, decimal/hex/binary literals,
  `UInt8(_:)` / `Int(_:)` conversions), `Bool`, `String` (`opaque` canonical
  Unicode or `asciiNoCR`), arrays (`[T]`), `Set<T>`, `Dictionary<K, V>`, tuples,
  optionals (`T?`), `Result<T, E>`, local stored `struct`s, and `enum`s
  (fieldless, associated-value, raw-value `Int`/`String`, generic, and recursive
  `indirect` value types).
- Swift 6 typed `throws(E)` (`throw`, `try`, `try?`, and `do`/`catch` with enum
  case matching and automatic rethrow), lowered to `SwiftResult<T, E>` with
  untyped `throws`/`rethrows`/`try!` rejected fail-closed.
- Unconstrained and `Equatable`/`Hashable`-constrained generics, synthesized
  structural `==`/`!=`, and empty conditional conformance extensions
  (`extension Box: Codable where T: Codable {}`).
- Arithmetic, short-circuit logic, `if`/`if let`/`switch` expressions, `while`
  and `for` loops, definite-init locals, tuple destructuring `let (a, b) = ...`,
  local value-path mutation, and pure inline collection closures (`map`,
  `filter`, `allSatisfy`, `contains(where:)`, `first(where:)`,
  `firstIndex(where:)`, and `Dictionary.merging(_:uniquingKeysWith:)`).
- Preconditions, postconditions, assertions, invariants, termination measures,
  ghost variables, quantifiers (`forall`/`exists`), `perm`, `//@ pure`
  functions/methods callable from contracts, and standalone `proofFiles`.

See the [verified subset](Docs/SUBSET.md) for exact limits and explicit
refusals, and [proof patterns](Docs/PROOF_PATTERNS.md) for practical
verification recipes.

### What a proof means

| Entry point | Default integer model |
| --- | --- |
| Unconfigured single-file `gen` / `check` | `swiftChecked`: prove supported executable arithmetic stays within 64-bit Swift `Int`. |
| Configured module | `mathematical`: unbounded integer arithmetic; Swift overflow safety is not proved. |

A configured module can choose either model. Specification arithmetic is
mathematical in both. A successful check proves the translated contracts and
safety obligations for inputs satisfying the preconditions and model domains.
`//@ assume` adds a trusted premise; it is not proved. `gen` alone is not a proof.

Two frontend text profiles are supported:
- `textProfile = "opaque"` ([design doc](Docs/DESIGN_OPAQUE.md)): models any
  valid Swift Unicode `String` by its canonical NFC scalar sequence with zero
  caller premise and zero axioms (admits `==`, `!=`, `.isEmpty`, `Set`/`Dictionary`/array
  membership; rejects `.count`, `+`, `.hasPrefix`, `.hasSuffix`).
- `textProfile = "asciiNoCR"` (default): models ASCII strings without `\r` with
  additive `.count`, `+`, `.hasPrefix`, and `.hasSuffix` (requires callers to
  uphold the ASCII/no-CR premise at the boundary).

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
module/proof-preservation regression test. The full
[`examples/`](examples/README.md) configuration selects unsupported text profiles
and collections; use the fixture above for a first proof.

## Documentation and development

- [Showcase repository (`lemmaswift-showcase`)](https://github.com/midspiral/lemmaswift-showcase): 12 end-to-end verified Swift 6 + Dafny 4.11 case studies (CRDTs, AVL Ropes, Raft, Double-Entry Ledger + Order Book, Bytecode Compiler, Binary Wire Codec, DPLL SAT, Brzozowski Regex, Red-Black Trees) with 0 `dafny audit` findings and macOS SwiftUI apps.
- [Tools guide](tools/README.md): implementation, compilation context, and tests.
- [Verified subset](Docs/SUBSET.md): current source-to-proof support.
- [Proof patterns](Docs/PROOF_PATTERNS.md): practical Dafny proof & `swiftChecked` recipes.
- [Opaque Unicode text](Docs/DESIGN_OPAQUE.md): canonical-NFC text profile design.
- [Annotations](Docs/ANNOTATIONS.md): contract syntax and placement.
- [Semantic translation](Docs/SEMANTIC_TRANSLATION.md): how Swift operations become Dafny obligations.
- [Codebase map](Docs/CODEBASE_MAP.md): source files and translation flow.
- [Diagnostics](Docs/DIAGNOSTICS.md): interpreting failures.

`tools/src/` contains the flat Swift implementation; `tools/fixtures/` contains
focused regression cases. `./tools/check.sh` builds and runs the current test
gate, including real Dafny proofs. It also requires Bash, jq, Node, and npm for
the paired LemmaScript tests. CI additionally builds `examples/` and the Wordle
app; a Swift build is not a proof of every example's contracts.
