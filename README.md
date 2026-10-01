# LemmaSwift

> Migration status: this branch is rebuilding the verifier as a flat, official
> Swift-toolchain-backed implementation in `tools/`. Start with the current
> [tools guide](tools/README.md) and [codebase map](Docs/CODEBASE_MAP.md).
> The architecture, package paths, environment notes, example output, and coverage
> descriptions below document the previous implementation and the migration
> target, not full parity in the rebuilt verifier. The supported CI environment is
> currently macOS with Xcode 26.5 / Swift 6.3.2; Linux integration is unvalidated.
> [SUBSET.md](Docs/SUBSET.md) describes the current frontend, separately from
> historical behavior and future work. The broader migration is not complete.

A verification toolchain for Swift. You write contracts as `//@` comments; `lemmaswift check`
proves them with [Dafny](https://dafny.org), or tells you which obligation it could not discharge.

```swift
//@ contract The guess number shown to the player, never past the last attempt.
//@ pure
//@ verify
//@ requires completed >= 0
//@ requires maximum > 0
//@ ensures \result >= 1
//@ ensures \result <= maximum
public static func attemptNumber(completed: Int, maximum: Int) -> Int {
  if completed >= maximum {
    return maximum
  } else {
    return completed + 1
  }
}
```

```
$ lemmaswift check
check: rendered example/Proofs/Core/.../WordGameAttemptRules.dfy [integer model: mathematical; text profile: ascii-no-cr-1]
check: manifest .../example/Proofs/proof-manifest.json

Dafny program verifier finished with 2 verified, 0 errors
check: verified by Dafny 4.11.0.
```

(Path segments elided. The manifest line prints the absolute path; the rendered line prints the
proof path relative to the repository.)

## What a successful check means

The exact claim depends on the module's integer model. The default is `mathematical`, chosen to keep
ordinary proofs close to LemmaScript:

- For every input satisfying the `//@ requires`, the mathematical translation satisfies every
  `//@ ensures` and proves modeled traps such as out-of-range indexing and division by zero absent.
- Ordinary `+`, `-`, `*`, and unary `-` use unbounded mathematical integers. Therefore the proof
  does **not** establish that the corresponding Swift execution cannot overflow. Its functional
  result applies to a Swift execution conditional on that execution not overflowing.

Set `integerModel = "swiftChecked"` for the stronger runtime claim. In that profile, every admitted
Swift integer value is bounded and executable trapping arithmetic adds an overflow obligation; a
successful check proves those operations do not overflow as well as proving the contract.

The setting is module-wide in `lemmaswift.toml`; omitting it selects `mathematical`:

```toml
[[modules]]
name = "Core"
sourceRoot = "Sources/Core"
proofRoot = "Proofs/Core"
integerModel = "mathematical" # or "swiftChecked"
textProfile = "asciiNoCR"     # or "utf8Bytes", "unicodeNFC", "grapheme"
```

Text is profiled the same way. `textProfile` selects which model of Swift `String` the proof is
made under — `asciiNoCR` (the default: ASCII without carriage return, where Dafny's `==` and
`|s|` are Swift's exactly), `utf8Bytes` (every string as its scalar sequence; byte and scalar
counts are exact, Swift's `==` and `.count` are refused), `unicodeNFC` (adds Swift's `==` through
a trusted, versioned normalization summary), or `grapheme` (adds `.count`, `Character`, the affix
queries, and the cluster APIs through a trusted, versioned segmentation summary). Each profile's
identity is stamped into every proof header and manifest and is part of freshness. What each one
proves and refuses is in [SUBSET.md](Docs/SUBSET.md); the design and its trust is in
[DESIGN_SWIFT_STRINGS.md](DESIGN_SWIFT_STRINGS.md).

The connected Swift frontend currently admits `asciiNoCR`: `String` values,
stored fields, enum payloads, literals, `==`/`!=`, and `[String].contains` flow
through to Dafny under that profile. The other text profiles still have backend
models but remain rejected by complete-module translation until their frontend
migration is finished.

Specification arithmetic stays mathematical in both profiles. A postcondition such as
`ensures \result == value + 1` describes a mathematical result; overflow checks come from the
Swift body that computes it. [DESIGN_SWIFT_CHECKED.md](DESIGN_SWIFT_CHECKED.md) records the
executable validation, known limitations, and hardening plan for the checked profile.

A configured Swift module is also the compilation and verification unit. LemmaSwift parses all
of its Swift files together, treats every `//@ verify` declaration as a root, and resolves those
roots with reachable trusted callables and struct/enum shapes in one symbol table. Unrelated app code
still contributes module provenance and freshness inputs, but does not have to fit the verification
subset. Cross-file and mutually recursive declarations are then partitioned back into one
additions-only proof pair per owning source. Shared helpers live once in
`proofRoot/__LemmaSwiftSupport.dfy`; `proofRoot/dfyconfig.toml` explicitly
lists that support file and the owned manual `.dfy` files. It never loads `.dfy.gen` baselines,
stale proofs, or another configured module through a recursive glob. One `check` can verify every
configured module, but it invokes Dafny separately for each project so their namespaces do not
collide. Naming a source path selects its complete owning module, not an isolated file.

By default a module reads every Swift file under its `sourceRoot`. In a repository where that
root also holds code outside the verified subset — or Swift the parser cannot read at all — the
module may instead name its exact source set:

```toml
[[modules]]
name = "Core"
sourceRoot = "."
proofRoot = "Proofs/Core"
sources = ["Util/Base64.swift", "Verified"] # root-relative files or subdirectories
```

With `sources` present, verification selects what the entries name. By default this is also
the compilation source set. `compilationSources` can provide additional files needed to compile
the selected sources; these files contribute compiler facts and freshness hashes, while their
annotations do not select proof roots. Entries are relative
paths inside `sourceRoot` — the proof tree keeps mirroring root-relative source paths — and an
entry that does not exist fails the run naming what was written, because quietly proving less
than the configuration selects would look identical to success. A file under the root but
outside the selection belongs to no module, so verifying it requires adding it to the list
rather than being adjacent to it. Target SDKs, build flags, search paths, bridging headers,
and dependency inputs are configured explicitly with `compilerArguments` and `dependencies`;
see [Compilation context](tools/README.md#compilation-context).

Annotations may be written immediately above a declaration or at the uninterrupted beginning of
its body; the two placements compose. Loop invariants work both before the loop and at the start of
its body. Typed binders (`forall(index: nat, ...)`) and `//@ type index nat` use the same `int`/`nat`
verification types as LemmaScript. At a nested-loop boundary, body-prefix annotations belong to
the enclosing loop, matching LemmaScript; put the inner loop's annotations inside its body.

`//@ pure` keeps a declaration logically callable. Expression-shaped bodies emit as Dafny
functions, while imperative pure bodies emit as `function by method` whose logical body
delegates to a bodyless `<function>_pure` slot that you define as an addition in the proof file
(`check` lists every slot still pending before it runs Dafny); their postconditions use a
deterministically named `<function>_ensures` companion lemma.

Unconstrained generic `//@ verify` free functions are supported as standalone declarations when
every type parameter occurs in a value parameter. They emit native Dafny `<T>` declarations, while
the parameter stays opaque: constraints, packs, generic `where` clauses, generic methods and
externs, and equality on the generic value remain refused. Swift-source calls to these helpers are
also refused until the frontend carries compiler-resolved declaration identities; syntax alone
cannot exclude imported or implicit-standard-library competitors. Generic verification requires a
source bundle with no explicit imports, attributes, or freestanding declaration macros. An
imperative generic `//@ pure` helper still needs its `_pure` slot defined in the proof file, like
every `function by method` above. See
[DESIGN_GENERIC_FREE_FUNCTIONS.md](DESIGN_GENERIC_FREE_FUNCTIONS.md) for the implemented/missing
declaration boundary. The broader roadmap is in
[DESIGN_SWIFT_GENERICS.md](DESIGN_SWIFT_GENERICS.md).

Enums whose cases carry verified associated-value types are verified as Dafny datatypes, and
exhaustive Swift `switch` statements are verified as Dafny matches. Contextual and qualified case
construction, immutable payload bindings, payload-free grouped cases, ignored payloads, and
`default` are supported. An exhaustive switch can also be the complete proof expression, providing
case tests and constructor-guarded associated-value bindings in contracts. Payload-free raw enums
backed by `Int`, `UInt8`, or (under a text profile
that models `==`) `String` additionally support explicit and inferred case values, `.rawValue`,
and the synthesized failable `Enum(rawValue:)` initializer. Other raw types, generic and indirect
enums, and advanced patterns remain explicit source-located refusals.

`Set` and `Dictionary` ride Dafny's native `set` and `map`, with keys limited to types whose Swift
equality is provably structural: `Bool`, `Int`, `UInt8`, `String` under `asciiNoCR`, containers
of those, and local structs and enums whose `Hashable` is the synthesized one. Range, sequence,
and (under `grapheme`) `String` loops are verified; set and dictionary iteration is not yet.

[SUBSET.md](Docs/SUBSET.md) is the single acceptance matrix: exactly what is verified today, and
what is refused with which reason.

Three things it deliberately does *not* say:

- **Nothing about calls that break your preconditions.** Those are outside the promise.
- **Nothing you did not write down.** The proof is only as strong as the contract.
- **Trusted parts stay trusted.** A `//@ extern` contract is assumed, not proved, which is why
  its owning generated artifact lists it in the header and the manifest records cross-file use.

Within the selected profile, this is a claim about *your* Swift semantics rather than a
similar-looking program. Swift `/` truncates toward zero where Dafny's is Euclidean; indexing
traps; `==` on a struct is whatever conformance you wrote where Dafny's is structural. Each
difference is encoded, stated as an obligation, or refused. The one deliberate abstraction is the
mathematical profile's explicitly reported omission of overflow safety.

**[Docs/SEMANTIC_TRANSLATION.md](Docs/SEMANTIC_TRANSLATION.md)** is the document to read. It states
the first principles the translation follows, every place the two languages disagree, and what was
done about each.

## Documentation

| | |
|---|---|
| [CODEBASE_MAP.md](Docs/CODEBASE_MAP.md) | where behavior lives and how a change travels through the pipeline |
| [SEMANTIC_TRANSLATION.md](Docs/SEMANTIC_TRANSLATION.md) | first principles, and how Swift becomes Dafny |
| [SUBSET.md](Docs/SUBSET.md) | what can be verified today, and what is refused |
| [ANNOTATIONS.md](Docs/ANNOTATIONS.md) | every `//@` directive and the specification dialect |
| [DIAGNOSTICS.md](Docs/DIAGNOSTICS.md) | the `file:line:column:` diagnostic format, shared with LemmaScript |
| [DESIGN_GENERIC_FREE_FUNCTIONS.md](DESIGN_GENERIC_FREE_FUNCTIONS.md) | implemented Stage 0 generic declaration support and current refusals |
| [TALKTIMER_PAIN_POINTS.md](Docs/TALKTIMER_PAIN_POINTS.md) | friction register from the 17-action Talk Timer case study |
| [DESIGN_SWIFT_GENERICS.md](DESIGN_SWIFT_GENERICS.md) | proposed Swift generic semantics, Swift–Dafny mismatches, and future stages |
| [DESIGN_SWIFT_HASHABLE.md](DESIGN_SWIFT_HASHABLE.md) | evidence-based `Hashable` keys, extension conformances, and keyed-collection roadmap |
| [DESIGN_SWIFT_STRINGS.md](DESIGN_SWIFT_STRINGS.md) | the text-profile family: what is proved about strings today, and the ladder to wider kinds |
| [GEN.md](GEN.md) | generation roadmap and current implementation status |

## Commands

| | |
|---|---|
| `lemmaswift check [options] [file] ...` | resolve, lower, emit Dafny, and prove it. Exits zero only if every obligation was discharged. Naming a file selects its whole configured module. |
| `lemmaswift regen [options] [file] ...` | render the proofs without proving them |
| `lemmaswift freshness [options]` | do source, transitive dependency, support, config, and proof hashes still match the manifest? What a build gates on. |
| `lemmaswift extract` / `info` `[options] <file-or-directory> ...` | inspect what the frontend sees, as JSON. Nonzero status for malformed annotations, JSON still printed. |
| `lemmaswift proof-paths [options] <file-or-directory> ...` | the source-to-proof path mapping |
| `lemmaswift version` | tool, Raw IR schema, and targeted Dafny version |

Options: `--config <path>` (an explicit `lemmaswift.toml`), `--module <name>` (module name when no
configuration is loaded), `--compact` (compact JSON), and for `check`: `--emit-only` (write the
Dafny but do not run it), `--timeout <secs>`, and `--dafny-arg <arg>` (repeatable pass-through).
`lemmaswift help` prints the same synopsis.

## Layout

```
toolchain/     the SwiftPM package: Unicode tables, compiler, hashing, frontend, Dafny backend, workspace, CLI
examples/      small standalone Swift-to-Dafny verification examples
example/       a Wordle app carrying contracts, and the proofs generated from it
Docs/          the documentation above
scripts/       what CI runs
```

## Requirements

Dafny 4.11.0, pinned and enforced: the generated `dfyconfig.toml` refuses any other version, and
CI asserts `dafny --version`, because a proof that verified under a different prover is not
evidence about this one. `scripts/install-dafny.sh <directory>` installs the supported release
from an official archive, verifies its SHA-256 digest, and selects the bundled Z3 4.14.1 used by
CI.

CI exercises Swift 6.1.2 and the proof pipeline on macOS and x86-64 Linux; the example iOS
application is built on macOS. The package itself declares `swift-tools-version: 6.1`, Swift
language mode 6, and swift-syntax `601.0.1` (the Swift 6.1 parser line); no exact compiler or
runtime version is enforced by the package or the CLI.

One profile is sensitive to the host: `grapheme` is faithful to the Unicode versions its
segmentation tables carry (16.0.0 and 17.0.0), and the test suite checks that the host Swift's
`Character` segmentation matches one of them. On Swift 6.3.3 that check fails — the host matches
neither — so `grapheme` proofs made there are claims about a runtime in the carried range, not
about that host. See [DESIGN_SWIFT_STRINGS.md §12](DESIGN_SWIFT_STRINGS.md).
