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

## Real-world examples

- **Brownfield (in-place, comments-only) — [`midspiral/Signal-iOS-lemmaswift`](https://github.com/midspiral/Signal-iOS-lemmaswift/tree/lemmaswift)** ([highlights & results](https://github.com/midspiral/Signal-iOS-lemmaswift/blob/lemmaswift/README_LemmaSwift.md)):
  Formally verifies **145 production Swift declarations** across **35 unmodified Signal-iOS source files** (23 `swiftChecked` modules, 1,055 Dafny obligations, 0 executable Swift lines modified) — covering safety-number commutativity and QR tamper detection, 80-byte message padding round-trip, LEB128 varints and backup header framing, X.509 ASN.1 DER parsing, call status FSMs, group admin-lockout invariants, and ring-buffer/ordered data structures, surfacing 7 real production bugs/crashes.
- **Greenfield case studies *(soon to be public)* — [`midspiral/lemmaswift-showcase`](https://github.com/midspiral/lemmaswift-showcase)**:
  A curated collection of **17 end-to-end verified Swift 6 + Dafny 4.11 projects** (**8,356 proof obligations**, **0 `dafny audit` findings**, and **16 runnable macOS/iOS SwiftUI apps**), including CRDTs, AVL Ropes, Raft, Double-Entry Ledger + Order Book, Bytecode Compiler, Binary Wire Codec, DPLL SAT, Brzozowski Regex, Red-Black Trees, Password Vault, Formula Spreadsheet, Decision Engine, TalkTimer, and KitchenScale.

## What is supported?

- Selected free functions, `struct`/`enum` instance, `static`, and `mutating`
  methods, `init`/`init?` initializers (including stored defaults and
  `self.init` delegation), `extension Foundation.Data` members/initializers,
  stateless `class` `static func`s, verified computed properties (`//@ verify`),
  and audited `//@ extern` functions, properties, constants, error initializers,
  and opaque types (`//@ extern opaque(...)`).
- `Int`, checked fixed-width integers (`UInt8`, `UInt16`, `UInt32`, `UInt64`,
  `Int32`, `Int64`, `UInt` with `.min`/`.max`, checked conversions,
  `bitPattern:`, overflow-reporting ops, pure-arithmetic bitwise/shift ops
  `& | ^ << >>`, and zero-axiom `T.random(in:)`), `Bool`, `Foundation.Data`
  (preserving slice `startIndex`), `Foundation.UUID`, `Range`/`ClosedRange`,
  `String` (`opaque` canonical Unicode or `asciiNoCR` with `Character`,
  function-local `String.Index`, lexicographic `<`/`<=`/`>`/`>=`, and radix parsing), arrays
  (`[T]` + fail-closed `ArraySlice`), `Set<T>`, `Dictionary<K, V>`, tuples
  (positional and labeled), optionals (`T?`), `Result<T, E>`, local stored
  `struct`s, and `enum`s (fieldless, associated-value, raw-value, generic, and
  recursive `indirect` value types).
- Swift 6 typed `throws(E)` and untyped `throws` (`any Error`, via zero-axiom
  `SwiftAnyError`), including `mutating throws`, `throw`, `try`, `try?`, and
  `do`/`catch` (`rethrows` and `try!` rejected fail-closed).
- Unconstrained and `Equatable`/`Hashable`-constrained generics (including
  `where` clauses and constrained extensions), synthesized structural `==`/`!=`,
  custom `<`/`-`/`+` operators & derived `Comparable` / `Swift.min`/`max`, and
  empty conditional conformance extensions.
- Arithmetic, short-circuit logic, `if`/`if let`/`if case`/`switch` (including
  tuple patterns, `fallthrough`, and tail `break`), `while` and `for` loops
  (with `\index`), Swift `assert`/`precondition`/`fatalError`, definite-init
  locals, tuple destructuring, local value-path mutation, non-capturing local
  `func` helpers, and pure inline collection closures (`map`, `compactMap`,
  `filter`, `reduce`, `allSatisfy`, `contains(where:)`, `first(where:)`,
  `firstIndex(where:)`, `lastIndex(where:)`, `zip(a, b).map`, and
  `Dictionary.merging(_:uniquingKeysWith:)`).
- Preconditions, postconditions, `\old(...)` in `mutating` methods, assertions,
  invariants, termination measures, ghost variables, quantifiers
  (`forall`/`exists`), `perm`, `//@ pure` functions/methods callable from
  contracts, standalone `proofFiles`, and fail-closed `stubModules` for
  brownfield Xcode workspaces.

See the [verified subset](Docs/SUBSET.md) for exact limits and explicit
refusals, [brownfield iOS design decisions](Docs/DESIGN_BROWNFIELD_IOS.md) for
how real production Swift files are verified in-place, and
[proof patterns](Docs/PROOF_PATTERNS.md) for practical verification recipes.

### What a proof means

| Entry point | Default integer model |
| --- | --- |
| Unconfigured single-file `gen` / `check` | `swiftChecked`: prove supported executable `Int` arithmetic stays within 64-bit Swift `Int`. |
| Configured module | `swiftChecked`: same 64-bit checked default; opt into unbounded executable `Int` explicitly with `integerModel = "mathematical"` (which does not prove Swift overflow safety). |

Specification arithmetic is mathematical in both models; see [the proof claim](Docs/SEMANTIC_TRANSLATION.md#the-proof-claim) for the authoritative defaults and model semantics. A successful check proves the translated contracts and safety obligations for inputs satisfying the preconditions and model domains. `//@ assume` adds a trusted premise; it is not proved. `gen` alone is not a proof.

Two frontend text profiles are supported:
- `textProfile = "opaque"` ([design doc](Docs/DESIGN_SWIFT_STRINGS.md#3-the-opaque-text-profile-canonical-unicode-strings)): models any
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

**Review any hand-written Dafny additions.** Compare each edited `.dfy` file
with its `.dfy.gen` baseline. A change can alter the meaning of generated code
even when `check` succeeds and `dafny audit` reports zero findings.
See [SI-35](Docs/ISSUES.md#si-35-proofadditions-structural-gate-bypasses-deferred-design-pass).

The root `lemmaswift.toml` verifies the Wordle attempt-number rule and has a
module/proof-preservation regression test. The full
[`examples/`](examples/README.md) configuration selects unsupported text profiles
and collections; use the fixture above for a first proof.

## Documentation and development

- [Get Started with LemmaSwift](Docs/GET_STARTED.md) & [`for-agents/`](for-agents/README.md): quickstart guide plus drop-in `AGENTS.md` and a cross-agent `lemmaswift` skill (`SKILL.md`).
- [Documentation index](Docs/README.md): full catalog of reference docs, implemented design docs, proposals, and historical archives.
- [Semantics & trust model](Docs/SEMANTICS.md): the formal proof claim, value representations, operational semantics, and explicit TCB boundaries.
- [Brownfield Signal-iOS verification (`Signal-iOS-lemmaswift`)](https://github.com/midspiral/Signal-iOS-lemmaswift/tree/lemmaswift): 23 `swiftChecked` modules across 35 unmodified Signal-iOS files (145 verified declarations, 1,055 proof obligations, comments-only; see [`README_LemmaSwift.md`](https://github.com/midspiral/Signal-iOS-lemmaswift/blob/lemmaswift/README_LemmaSwift.md)).
- [Greenfield showcase (`lemmaswift-showcase`)](https://github.com/midspiral/lemmaswift-showcase) *(soon to be public)*: 17 end-to-end verified Swift 6 + Dafny 4.11 case studies (8,356 proof obligations, 0 `dafny audit` findings, and 16 native macOS/iOS SwiftUI apps).
- [Tools guide](tools/README.md): layered implementation, compilation context, differential conformance oracle, and tests.
- [Verified subset](Docs/SUBSET.md): current source-to-proof support.
- [Proof patterns](Docs/PROOF_PATTERNS.md): practical Dafny proof & `swiftChecked` recipes.
- [Design docs](Docs/README.md#design-docs): [architecture](Docs/DESIGN_ARCHITECTURE.md), [workspaces & proofs](Docs/DESIGN_WORKSPACE_AND_PROOFS.md), [value semantics](Docs/DESIGN_VALUE_SEMANTICS.md), [checked integers & data](Docs/DESIGN_SWIFT_CHECKED.md), [strings](Docs/DESIGN_SWIFT_STRINGS.md), [hashable & collections](Docs/DESIGN_SWIFT_HASHABLE.md), [generics](Docs/DESIGN_SWIFT_GENERICS.md), [throws](Docs/DESIGN_THROWS.md), [opaque types](Docs/DESIGN_OPAQUE_TYPES.md), [stub modules](Docs/DESIGN_STUB_MODULES.md), [brownfield iOS](Docs/DESIGN_BROWNFIELD_IOS.md), and [protocols proposal](Docs/proposals/DESIGN_PROTOCOLS.md).
- [Annotations](Docs/ANNOTATIONS.md): contract syntax and placement.
- [Semantic translation](Docs/SEMANTIC_TRANSLATION.md): how Swift operations become Dafny obligations.
- [Codebase map](Docs/CODEBASE_MAP.md): source files and translation flow.
- [Diagnostics](Docs/DIAGNOSTICS.md): interpreting failures.
- [Known soundness issues](Docs/ISSUES.md): audited soundness bugs, trust boundaries, and resolved fixes.

`tools/src/` contains the Swift implementation organized into five dependency
layers (`Core/`, `Trust/`, `Compiler/`, `Frontend/`, `CLI/`); `tools/fixtures/`
contains focused regression cases. `./tools/check.sh` builds and runs the full
test gate, including real Dafny proofs, the soundness regression suite, and the
Swift-vs-Dafny differential conformance oracle. It also requires Bash, jq, Node,
and npm for the paired LemmaScript tests. CI additionally builds `examples/` and
the Wordle app; a Swift build is not a proof of every example's contracts.
