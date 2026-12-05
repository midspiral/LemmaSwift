# LemmaSwift: Swift-to-Dafny Verification Toolchain — Engineering Plan

> Historical plan: this document contains early pre-release commitments and state snapshots that
> are no longer authoritative. [GEN.md](../GEN.md) owns generation direction and sequencing;
> [DESIGN.md](../DESIGN.md) and the other reference docs describe the current tree. In particular,
> requirements below that make bounded integer/overflow verification unconditional are superseded:
> `mathematical` is now the default module model and `swiftChecked` is opt-in. No compatibility or
> migration work is required before the first release. The historical instruction to
> alphabetically sort declarations is also superseded: current IR and generation preserve
> authored declaration order, using deterministic path order only between Swift source files.
> The historical proof-workspace sketch in §5.8 is also superseded by
> [GEN.md §7](../GEN.md#7-module-and-artifact-layout): Phase 3 emits every declaration exactly
> once, emits shared support once per configured Swift module, lists project inputs explicitly,
> and verifies each configured module as one Dafny program without a per-source import graph.
> That Phase 3 contract is implemented as of 2026-08-23: module-wide resolution/lowering,
> source-owned top-level fragments, generated-only shared support, exact-input per-module Dafny
> projects, ordered statement-call temporaries, and SCC-aware dependency freshness are current
> behavior. The defect tables and PR sequence below remain an intentionally unedited historical
> snapshot, not a list of current gaps.

Historical snapshot status (2026-08-17): **pre-1.0, not shippable.** At that time the pipeline was
severed between Verification IR and Dafny text, and no Dafny had been executed in the repository.

This document originally used MUST / MUST NOT / SHOULD as normative language. Those words are
retained to preserve the snapshot, but no longer override the current references linked above.

---

## 1. Product definition

### 1.1 What LemmaSwift is

A command-line compiler that translates a deliberately restricted subset of Swift, plus
machine-checkable contracts written in `//@` comments, into Dafny, and then discharges those
contracts with the Dafny verifier.

```text
Annotated Swift
  → Swift syntax frontend (SwiftParser/SwiftSyntax)
  → annotation + specification parser
  → Raw IR            (Swift-shaped, unresolved)
  → semantic + type resolution
  → Typed IR          (resolved, Swift semantics explicit)
  → verification lowering
  → Verification IR   (language-neutral, backend-agnostic)
  → Dafny emission
  → dafny format --check / verify / audit
```

### 1.2 What LemmaSwift is not

- Not a program synthesiser. Dafny is the sole authority on whether a proof holds.
- Not a Swift compiler. `swiftc` MUST have type-checked the input before translation runs;
  LemmaSwift consumes syntax and a narrow local resolution, not full Swift semantics.
- Not a whole-app verifier. SwiftUI, platform adapters, networking, storage, clocks,
  randomness, and third-party SDKs are permanently outside the verified boundary.
- Not a linter. A construct is either in the supported subset with one documented meaning,
  or it is a hard error with a source location.

### 1.3 The single promise the product makes

> Every Dafny obligation LemmaSwift emits is derived mechanically from the cited Swift
> source, under the assumptions enumerated in the audit manifest.

Everything in this plan exists to keep that sentence true. A change that makes the tool more
capable but weakens that sentence is a regression, not a feature.

---

## 2. Soundness contract (normative)

These are the invariants a reviewer checks before approving any change to the translator.

| ID | Requirement |
|---|---|
| S1 | The tool MUST accept only constructs enumerated in §7. Anything else is a source-located error. |
| S2 | An unsupported construct MUST NOT be skipped, approximated, or downgraded to a warning. |
| S3 | An unknown call MUST NOT become an `extern`, an axiom, or an `assume`. Trust is declared by a human, never inferred. |
| S4 | Every IR node MUST carry a source span that survives to the emitted Dafny as a comment. |
| S5 | Dafny emission MUST be a pure function of (Verification IR, emitter version). Same input, byte-identical output, on any machine, in any working directory, in any locale. |
| S6 | Every trusted assumption (`extern`, `assume`, `{:axiom}`, verification-disabling attributes) MUST appear in the audit manifest with symbol, contract, source location, and human-supplied reason. |
| S7 | A verification result MUST be invalidated when the source hash, contract hash, dependency hash, tool version, or Dafny version changes. |
| S8 | A hand-edited `.dfy` MUST be additions-only relative to its generated `.dfy.gen`. Any deletion or modification of generated text fails the build. |
| S9 | Cross-file verified calls MUST link by proof identity (source hash + contract hash + verified status), not by name. |
| S10 | User-facing diagnostics MUST describe the missing capability. They MUST NOT reference internal roadmap phases. |

S10 is currently violated in shipped code; see §4.1.

---

## 3. Current state, verified by inspection

Toolchain: 6,422 lines across 32 source files, 749 lines across 8 test files, 25 tests, all
passing (`./scripts/swift-toolchain-test.sh`, exit 0). Local Swift 6.1.2, Xcode 16.4,
XcodeGen 2.44.1. **Dafny is not installed. .NET is not installed.**

### 3.1 What genuinely works

- SwiftPM package with the five-target inward dependency graph, `swiftLanguageModes: [.v6]`,
  swift-syntax pinned `exact: "601.0.1"` with a committed `Package.resolved`.
- Frontend: declaration collection, annotation attachment for both declaration-leading and
  LemmaScript-style body-prefix placement, Swift parser diagnostics with UTF-8 spans, composition
  across both placements, and rejection of detached/malformed/duplicate annotation blocks.
- Specification lexer/parser producing a structured AST
  (`SpecificationParser.swift`, 453 lines).
- Raw IR: versioned, `Codable`, sorted-key JSON, source hashes, stable symbol IDs, explicit
  eligibility issues (`RawIR.swift:270`).
- Semantic resolver (`SemanticResolver.swift`, 1,096 lines) producing Typed IR with bounded
  integers, overflow and divide-by-zero obligation flags, optionals, sequences, call
  classification.
- Verification lowering (`LoweringSupport.swift`) producing a versioned Verification IR.
- Proof workspace machinery: path mirroring, atomic writes, additions-only merge, manifest,
  freshness recomputation, `dfyconfig.toml` rendering.
- Dafny process runner with argv-array invocation (no shell), timeout, file-backed output
  capture to avoid pipe deadlock, injectable launcher for tests.
- CLI commands `extract`, `info`, `proof-paths`, `version`.

### 3.2 What does not exist

| Capability | Reality | Evidence |
|---|---|---|
| Dafny text emission | Stub that throws unconditionally | `DafnyBackend.swift:9-12` |
| `gen` / `gen-check` / `check` / `regen` commands | Absent from the CLI | `main.swift:50-83` |
| Loops (`while`, `for`, `repeat`) | Rejected at Raw IR | `RawSyntaxBuilder.swift:63,78,85` |
| `invariant` / `decreases` / `assert` | Rejected at attachment | `DeclarationCollector.swift:626-634` |
| Quantifiers (`forall`, `exists`) in resolution | Rejected | `SemanticResolver.swift:1092-1093` |
| Structs / enums / datatypes in Verification IR | Only functions are modelled | `LoweringSupport.swift:53-62` |
| Transitive reachability from `//@ verify` roots | Not implemented | §3.8 of the old plan; no call-graph walk anywhere |
| Cross-file dependency hashing | `dependencyHash` is aliased to `sourceHash` | `ProofGeneration.swift:31`, `ProofFreshness.swift:103` |
| Extern / assumption manifest | Not produced | no writer exists |
| `Proofs/` directory | Does not exist on disk | `ls Proofs` → no such file |
| Any executed Dafny run | Never happened | `dafny` not installed; CI never installs it |

### 3.3 The severed pipeline

`SemanticResolver`, `VerificationLowerer`, `ProofWorkspaceGenerator`,
`ProofWorkspaceFreshnessChecker`, `ProofAdditionsOnly`, and `DafnyRunner` — roughly 2,800
lines — are reachable **only from tests**. The `lemmaswift` binary imports `DafnyBackend`
solely to print a version string (`main.swift:40`). `ProofWorkspaceFreshnessChecker` has no
caller at all, in product or test code.

This is the defining fact about the project's state. The plan's previous §13 described the
tool as an M0/M1 extraction slice; that understated the library and overstated the product.
Both readings were wrong in the same direction: **there is a large, tested, well-factored
library behind a CLI that cannot reach it.**

### 3.4 The example is not a verification kernel

`WordGameScoringKernel.swift` is named as if it were the pure kernel described in §8, but it
uses `String` (line 25), `Character`, `Unicode.Scalar` (line 97), and
`[UInt8: Int]` dictionaries (line 72) — all outside the subset, all rejected by the frontend.
`GuessScorer.evaluate` is additionally `throws(WordGameError)` and calls `zip`/`map` with
closures. No file in `example/Sources/Core` is currently translatable.

---

## 4. Defect register

Every item here blocks 1.0. Severity: **B** blocks correctness of the soundness promise,
**C** blocks CI trustworthiness, **H** is hygiene that a production repo must not ship without.

### 4.1 (B) Roadmap labels leak into the product surface

User-facing errors and public API name internal project phases:

- `DafnyBackend.implementationMilestone = "M2"` — a *public static* API member
  (`DafnyBackend.swift:5`).
- `"Dafny emission for '…' requires the M2 semantic-lowering milestone."`
  (`DafnyBackend.swift:20`).
- `"Contract directive '…' is outside the M2 semantic subset."`
  (`SemanticResolver.swift:499`).
- `"Lambdas and quantifiers are outside the M2 semantic subset."`
  (`SemanticResolver.swift:1093`).
- `"Only 'contract' may annotate this declaration kind in M1."`
  (`DeclarationCollector.swift:559`).
- `"M1 permits 'extern' only on bodyless protocol requirements."`
  (`DeclarationCollector.swift:595`).
- `"Loop and statement directives are planned for the M3 Raw IR schema."`
  (`DeclarationCollector.swift:632`).
- `SemanticSupport.milestone` and `LoweringSupport.milestone` public constants.

"M2" is meaningless to anyone outside this repository, and it dates the binary against a
roadmap the user cannot see. **Required fix:** delete every `milestone` constant, and rewrite
each message to name the capability and the workaround. Add a test that greps the compiled
diagnostic catalogue for `/\bM[0-9]\b/` and fails. Examples:

| Before | After |
|---|---|
| `Lambdas and quantifiers are outside the M2 semantic subset.` | `Quantifiers are not yet supported in resolved contracts. Rewrite the contract without 'forall'/'exists', or mark the declaration '//@ extern' and record the assumption.` |
| `Dafny emission for 'Core' requires the M2 semantic-lowering milestone.` | `Dafny emission is not implemented for module 'Core'. lemmaswift can currently extract and resolve this module but cannot produce a proof artifact.` |
| `Loop and statement directives are planned for the M3 Raw IR schema.` | `'invariant', 'decreases', and 'assert' require loop support, which lemmaswift does not yet provide. Remove the directive or exclude this declaration from '//@ verify'.` |

Corollary rule for §14: release gates in this document are named after the capability they
unlock. They are planning vocabulary and MUST NOT appear in code, diagnostics, JSON, or
`--help`.

### 4.2 (B) The specification language is undefined and contradicts itself

The previous plan advertised Swift-flavoured contracts:

```swift
//@ ensures \result.count == 5
```

The implemented and tested grammar is TypeScript-flavoured. `SpecificationSyntax.swift`
defines `undefinedLiteral` and `lambda` node kinds; the parser test asserts on
`\result.letters.length`, `===`, `"correct"` string literals, and arrow lambdas
(`SpecificationParserTests.swift:5-24`). Every contract in the example uses `.length`,
`!== undefined`, `===`, and `forall(i, …)` (`WordGameScoringKernel.swift:14,23-24,62-69`).

These comments are specification-language expressions, not Swift expressions. The implemented
decision is one LemmaScript-aligned grammar with Swift-friendly aliases, not competing dialects or
a migration flag. Aliases normalize to the same Raw syntax tree before resolution:

| Concept | shared spelling | additional Swift-friendly spelling |
|---|---|---|
| Sequence length | `xs.length` | `xs.count` |
| Absence | `undefined` | `nil` |
| Value equality | `===`, `!==` | `==`, `!=` |
| Universal | `forall(i, …)`, `forall(i: nat, …)` | — |
| Existential | `exists(i, …)`, `exists(i: int, …)` | — |
| Implication / equivalence | `==>`, `<==>` | — |
| Return value | `\result` | — |
| Higher-order | *(rejected; rewrite as a quantifier)* | — |

The grammar is versioned by `RawSourceFile.specificationLanguageVersion` (currently
`"lemmaswift-spec-0.2"`). Typed `int`/`nat` quantifier binders and canonical equality aliases are
covered by the shared LemmaScript/LemmaSwift conformance corpus.

### 4.3 (B) Two definitions of "verification root"

The frontend attaches annotations through a real parser. The workspace decides which files
get proof artifacts by scanning raw text for a line starting with `//@` whose remainder is
`verify` — `ProofGeneration.swift:402-409`, duplicated verbatim in
`ProofFreshness.swift:89-94`.

Consequences: a `//@ verify` inside a string literal or inside commented-out code selects a
file; an annotation the frontend rejected as malformed still selects a file; the two
implementations can drift apart independently.

**Required fix:** delete both text scanners. `ProofWorkspaceGenerator` and the freshness
checker MUST consume the Raw IR (or Typed IR) produced by the frontend and select
declarations whose parsed annotation set contains `verify`. Selection logic exists in exactly
one place.

### 4.4 (B) Dependency hashing is a placeholder

`DafnyProofSourceUnit.init` defaults `dependencyHash` to `sourceHash`
(`ProofGeneration.swift:31`) and `ProofFreshness.selectedSources` passes
`dependencyHash: sourceHash` unconditionally (`ProofFreshness.swift:103`). No caller ever
supplies a real value, and no call-graph walk exists.

This makes S7 and S9 unenforceable. Editing a verified callee's body in another file leaves
every caller's proof marked fresh. **Required fix:** implement reachability over Typed IR
symbol IDs and define `dependencyHash` as the SHA-256 of the sorted list of
`(calleeSymbolID, calleeSourceHash, calleeContractHash)` triples over the transitive verified
call closure. Until it is implemented, `check` MUST refuse to report success for any module
containing a cross-file verified call.

### 4.5 (B) Files without `//@ verify` never receive a Dafny unit

Selection is per-file, so a supporting type or helper in a file with no `//@ verify` produces
no Dafny declaration, and a verified caller in another file cannot reference it. The old §3.8
step 2 ("resolve the Core functions and types transitively reachable from those verification
roots") describes the correct behaviour and is not implemented. Same fix as §4.4.

### 4.6 (B) Hand-rolled SHA-256 sits in the trust base with one test vector

`SourceDigest.sha256` is a from-scratch implementation (`SourceDigest.swift`, 118 lines). The
only test is the single-block `"abc"` vector (`SpecificationParserTests.swift:44-49`). The
multi-block padding path — every real source file — is untested. A padding bug would produce
stable-but-wrong digests, so freshness checks would keep passing and nothing would surface it.

**Required fix:** use `CryptoKit.SHA256` on Apple platforms and `swift-crypto` elsewhere.
Platform floor is already `.macOS(.v13)`, so CryptoKit is available. If a dependency-free
implementation is genuinely required, add the full NIST CAVP short-message and long-message
vectors plus a differential test against CryptoKit.

### 4.7 (B) Two conflicting tool-version constants

`SwiftSourceFrontend.generatorVersion = "0.1.0-dev"` stamps Raw IR
(`SwiftSourceFrontend.swift:9`), while `ProofManifestConstants.defaultToolVersion = "0.1.0"`
stamps the proof manifest and drives the `staleToolVersion` check
(`ProofManifest.swift:6`, `ProofFreshness.swift:34`). Two sources of truth for the value that
invalidates proofs.

**Required fix:** one `LemmaSwiftVersion.current` constant in `LemmaSwiftCompiler`, consumed
everywhere, asserted equal to the release tag by a CI check.

### 4.8 (C) `dfyconfig.toml` has never been parsed by Dafny

`DfyConfigGenerator.render` emits `include = ["**/*.dfy"]` **inside** the `[options]` table
(`DfyConfig.swift:36-37`). Dafny project files take `includes` and `excludes` as top-level
arrays, with `[options]` reserved for verifier options. Since Dafny has never run against
this repo, the file has never been validated at all.

**Required fix:** install Dafny 4.11.0, render the config, and make `dafny verify` on it a
test that runs in CI. Do not hand-tune the TOML from documentation alone — the acceptance
criterion is that the pinned binary accepts it.

### 4.9 (C) CI cannot pass, and its one drift check cannot fail

`.github/workflows/ci.yml` runs `scripts/dafny-verify.sh` and `scripts/dafny-audit.sh`. Both
exit 1 when `Proofs/dfyconfig.toml` is missing, and `Proofs/` does not exist. The workflow
never installs Dafny or .NET, so even with the directory present the step would fail on
`command not found`.

Worse, `scripts/check-generation-drift.sh` regenerates the Xcode project and runs
`git diff --exit-code -- example/Wordle.xcodeproj`, but `.gitignore` contains
`Wordle.xcodeproj/`. The path is never tracked, so the diff is always empty and the check
always passes. It is a green light wired to nothing.

Additional gaps against the pipeline described in §13: no version banner, no Xcode/Swift
selection, `actions/checkout@v4` is a floating tag rather than a commit SHA, no `gen-check`
byte-diff, no `dafny format --check`, no artifact retention, and the cross-platform
translator job is fused to the macOS app job.

### 4.10 (H) Hardcoded Dafny path and no version assertion

`DafnyRunnerConfiguration` defaults `executableURL` to `/usr/local/bin/dafny`
(`DafnyRunner.swift:30`) — wrong on Apple Silicon Homebrew (`/opt/homebrew/bin`), wrong for
`dotnet tool` installs, wrong on Linux. The runner also never executes `dafny --version` to
confirm it is talking to 4.11.0, despite `DafnyRunnerConfiguration.supportedVersion` existing.

**Required fix:** resolve in order — `--dafny <path>`, `LEMMASWIFT_DAFNY`, `PATH` lookup —
then run `dafny --version` once and hard-fail on mismatch with the pinned version.

### 4.11 (H) `.dfy.gen` files are not protected from the formatter or from edits

Generated artifacts are written next to hand-editable proofs. Nothing prevents
`dafny format` from rewriting a `.dfy.gen`, and nothing marks them read-only or excluded
from editor tooling. **Required fix:** exclude `**/*.dfy.gen` in the project file, add a
generated-file header banner, and add a CI check that every `.dfy.gen` matches its manifest
hash.

### 4.12 (H) Repository hygiene

- `README.md` is two lines. A verification tool's README must state the soundness promise,
  the supported subset, the trust boundary, and how to reproduce a verification run.
- `.cache/` and `.derivedData/`, both created by `scripts/*.sh`, are not in `.gitignore`.
- No `SECURITY.md`, no `CODEOWNERS`, no release/packaging story, no changelog.
- `LICENSE` exists but is unreferenced from `Package.swift` or `README.md`.
- No `Docs/SPEC_LANGUAGE.md`, no `Docs/SUBSET.md`, no `Docs/DIAGNOSTICS.md` — all three are
  required deliverables under §5, §7, and §6.

---

## 5. Compiler pipeline (corrected specification)

### 5.1 Annotation placement

Runtime Swift stays ordinary compilable Swift. Contracts live in `//@` comments placed
immediately above the declaration:

```swift
//@ contract Score one validated five-letter guess.
//@ verify
//@ pure
//@ requires secret.count == 5
//@ requires guess.count == 5
//@ ensures \result.count == 5
func scoreGuess(secret: [Letter], guess: [Letter]) -> [LetterResult] {
    …
}
```

Declaration-leading and LemmaScript body-prefix layout are equally supported permanent forms.
Clauses from both placements compose in source order for declarations and loops. At a nested
boundary the enclosing construct owns its body-prefix comments, matching LemmaScript: comments
before a first nested loop describe the outer loop, and comments for the inner loop go inside its
body. Detached, duplicated, conflicting-singleton, or malformed blocks are source-located errors.

Directive vocabulary:

| Directive | Meaning | Status |
|---|---|---|
| `contract` | Human intent. Ignored by the prover, preserved in IR and emitted Dafny. | works |
| `verify` | Include this declaration in verification. | works |
| `requires` | Precondition. | works |
| `ensures` | Postcondition; `\result` binds the return value. | works |
| `pure` | Declaration remains logically callable; imperative bodies use `function by method`. | works |
| `extern` | Trusted, unverified boundary. Requires a reason. | partially — bodyless protocol requirements only |
| `invariant` | Loop invariant, before the loop or at its body prefix. | works |
| `decreases` | Recursive or loop termination measure. | works for recursion and `while`; explicit `for` measures are refused |
| `type` | Refine an `Int` binding to verification `int` or `nat`. | works for parameters, results, and `let`/`var` locals |
| `assert` | Intermediate obligation. | works |
| `assume` | Explicit trusted fact. | works and emits `assume {:axiom}` |

`assume` is never an escape hatch for unsupported Swift. It is a deliberate, reviewed,
manifest-listed hole in the proof.

### 5.2 Swift frontend

SwiftParser/SwiftSyntax, retaining trivia and precise UTF-8 source ranges. SwiftSyntax is not
a type checker: it gives no authoritative overload resolution, no Foundation semantics, no
protocol dispatch. Verified declarations therefore MUST carry explicit types that a small
local resolver can decide without ambiguity.

`swiftc` MUST have type-checked the sources before translation. `check` MUST verify this
(build the SwiftPM/Xcode target, or accept a caller-supplied proof of a successful build) and
refuse to proceed otherwise. Verifying source the Swift compiler rejects is meaningless.

### 5.3 Specification parser

A real lexer and Pratt parser over SL1 (§4.2). Regex substitution is not acceptable — nested
expressions, precedence, quantifier binders, and implication all require structure. Specs are
parsed independently of the body and resolved later against the same symbol and type
environment, so a contract can never quietly mean something the body does not.

Node kinds: literals, variables, unary/binary operators, implication, equivalence, member
access, subscript, calls to approved pure functions, `\result`, `forall`/`exists` with typed
binders, optional tests, sequence length and element predicates.

### 5.4 Raw IR

Swift-shaped, source-accurate, no resolved semantics. `Codable`, versioned, deterministic
under encoding, inspectable via `extract`, composed of expression nodes rather than opaque
strings. Implemented.

### 5.5 Semantic resolver and Typed IR

Owns the meaning of the subset: lexical scoping, explicit types, enum cases and switch
exhaustiveness, optional narrowing, purity classification, bounded integer behaviour with
explicit overflow obligations, sequence element types and bounds, contract name resolution,
and rejection of everything else.

Swift integers MUST NOT be modelled as unbounded mathematical integers. Prefer `UInt8` and
narrow `Int`; emit range and overflow obligations wherever arithmetic is permitted. Already
implemented for the scalar fragment, including overflow and divide-by-zero flags.

Every Typed IR expression carries a resolved type and a call classification. Cross-file calls
additionally carry source hash, contract hash, tool version, and verified-dependency identity
(§4.4 — not yet real).

### 5.6 Verification IR

Language-neutral and backend-oriented; all Swift-specific behaviour is made explicit before
this boundary. Versioned and serialisable so a second proof backend can be added without
re-parsing Swift.

Currently models functions, parameters, contracts, statements, expressions, bounded integers,
optionals, and sequences. **Missing and required:** algebraic datatypes, immutable records,
loop constructs with invariants and decreases clauses, assertions, quantifiers, and declared
external assumptions.

### 5.7 Dafny backend

The emitter maps Verification IR to deterministic Dafny 4 text:

- structs and enums → datatypes / records;
- immutable arrays → sequences;
- bounded values → subset types, bit-vectors, or integers with explicit range obligations;
- optionals → an explicit option datatype in the emitted preamble;
- contracts → `requires` / `ensures`;
- loops → `invariant` / `decreases`;
- trusted externs → explicit assumptions, each mirrored into the audit manifest.

Determinism requirements (S5): sort declarations and paths by a total order independent of
filesystem enumeration; normalise newlines to `\n` with a trailing newline; force `en_US_POSIX`
collation and `Locale`-independent number formatting; emit repository-relative paths only;
stamp source hash, IR version, tool version, and Dafny version into the header. No timestamps,
no absolute paths, no machine identifiers.

### 5.8 Proof workspace

> Historical workspace sketch. Do not use this section as the Phase 3 linkage specification;
> [GEN.md §7](../GEN.md#7-module-and-artifact-layout) owns the current single-owner,
> whole-module artifact contract.

Module roots are declared explicitly, never inferred from Xcode groups:

```toml
# lemmaswift.toml
version = 1

[[modules]]
name = "Core"
sourceRoot = "example/Sources/Core"
proofRoot  = "Proofs/Core"
```

Output paths mirror the source tree deterministically:

```text
example/Sources/Core/Features/WordGame/Core/Reducers/WordGameReducer.swift
  → Proofs/Core/Features/WordGame/Core/Reducers/
        WordGameReducer.dfy.gen
        WordGameReducer.dfy
```

Generation:

1. Extract Raw IR for all configured source roots.
2. Select declarations whose **parsed** annotations contain `verify` (§4.3).
3. Resolve the transitive closure of verified callees and referenced types (§4.4, §4.5).
4. Preserve each contributing file's path relative to its module source root.
5. Emit one deterministic Dafny unit per contributing file.
6. Skip UI, platform adapters, and files contributing nothing.
7. Record every source→proof mapping with source, contract, and dependency hashes, plus tool
   and Dafny versions, in `Proofs/proof-manifest.json`.

Regeneration-safe command model:

| Command | Behaviour |
|---|---|
| `gen` | Regenerate all `.dfy.gen`. Seed `.dfy` from `.dfy.gen` only when absent. Never overwrite an existing `.dfy`. |
| `gen-check` | Render and compare without touching the working tree. Non-zero on any byte difference. CI-safe. |
| `regen` | Three-way merge using the previous `.dfy.gen` as the merge base, preserving manual proof additions. Fails loudly if the base is missing. |
| `check` | `gen-check` + freshness + `dafny format --check` + `dafny verify` + `dafny audit`, with a machine-readable report. |

Invariants: `.dfy.gen` is never hand-edited; an existing `.dfy` is the verified source of
truth; `.dfy` MUST be additions-only over `.dfy.gen` (S8); renamed or deleted Swift files
surface as stale manifest entries rather than silent deletion of possible manual proofs; stale
source, contract, dependency, tool, or Dafny hashes invalidate the result.

Most of this exists in `ProofGeneration.swift` and is well-factored — including the
write-nothing-until-everything-validates ordering at `ProofGeneration.swift:333-338`. It is
unreachable from the CLI (§3.3).

### 5.9 Dafny verification

```text
dafny format --check Proofs
dafny verify        Proofs/dfyconfig.toml
dafny audit         Proofs/dfyconfig.toml
```

Results MUST be reported precisely, in this shape and no stronger:

> `Core` verified against its contracts under Dafny 4.11.0, subject to *N* assumptions listed
> in `Proofs/audit-manifest.json`.

"Verified" without the assumption count is a prohibited phrasing in output, README, and
release notes.

---

## 6. Diagnostics

A verification tool is judged on its refusals. Every rejection MUST carry:

1. A stable code, `LSW####`, never renumbered once released.
2. A source span with file, line, column, and UTF-8 offset.
3. A statement of what is not supported, in the user's vocabulary.
4. A concrete next action: rewrite this way, or exclude, or declare `extern` with a reason.

Code ranges: `LSW1xxx` frontend/parse, `LSW2xxx` annotation/spec, `LSW3xxx` resolution/type,
`LSW4xxx` unsupported-subset, `LSW5xxx` lowering/emission, `LSW6xxx` workspace/freshness,
`LSW7xxx` Dafny invocation, `LSW8xxx` configuration.

Deliverable: `Docs/DIAGNOSTICS.md`, generated from the code so it cannot drift, with one entry
per code. Enforcement: a test that fails on any diagnostic message matching `\bM[0-9]\b`
(§4.1) or lacking a code.

---

## 7. Supported Swift subset

Accepted:

- pure free or static functions;
- explicit parameter and return types;
- `Bool`, `UInt8`, narrow `Int` with declared bounds;
- immutable structs;
- simple enums, including associated values;
- optionals;
- fixed-length validated sequences;
- local `let`, limited local `var`;
- arithmetic, comparison, boolean expressions;
- `if`, `guard`, exhaustive `switch`, `return`;
- loops with explicit `invariant` and `decreases`.

Rejected, each with a distinct `LSW4xxx` code:

- `String`, `Character`, `Unicode.Scalar`, normalisation, locale-sensitive operations;
- Foundation collections and APIs;
- dictionaries and sets;
- classes, identity, inheritance, reference mutation;
- generics and protocol dispatch;
- closures and higher-order collection methods (`map`, `filter`, `zip`, `allSatisfy`, …);
- `inout` and `mutating`;
- throwing functions, including typed `throws`;
- floating point;
- macros, `#if`, unsafe code;
- actors, tasks, `async`/`await`;
- unknown external calls.

Deliverable: `Docs/SUBSET.md` — one row per construct, its verification meaning or its
rejection code, plus a fixture proving each row. The exit condition for the subset workstream
is that this table has no blank cells.

---

## 8. First proof target

Do not translate the current `String`/`Character`/`Dictionary` implementation. Grapheme
clusters, normalisation, dictionary semantics, closures, and mutation make it the worst
possible first target.

Build a genuine kernel — a new file, not a rename of the existing one (§3.4):

```text
Letter      = UInt8 constrained to 0...25
Word        = exactly 5 Letter values
Marking     = exactly 5 LetterResult values
```

The unverified UI boundary owns trimming, casing, Unicode, and conversion, and MUST
runtime-check the kernel's preconditions before every call. That runtime guard is part of the
trusted computing base and MUST be listed as such.

Properties to prove:

1. Output length is always five.
2. Every exact-position match is marked correct.
3. No letter is credited more times than it occurs in the secret.
4. Correct matches are consumed before misplaced matches.
5. Scoring is deterministic.
6. All result values are valid enum cases.
7. All sequence accesses are in bounds.
8. All loops terminate.

Properties 3 and 4 are the ones that catch real Wordle bugs, and both need quantifiers and
loop invariants — neither of which the resolver supports today (§3.2). They are the true
scope of the kernel workstream.

After the scorer, model feature behaviour as a pure transition:

```text
(State, Action) -> (State, [Effect])
```

This makes reducer invariants and stale-response behaviour expressible without verifying
SwiftUI or executing effects.

---

## 9. Trust boundary

The trusted computing base, which MUST be reproduced verbatim in `README.md`:

1. The Swift compiler result relied on before translation.
2. The Swift-to-Raw-IR frontend.
3. Semantic and type resolution.
4. Lowering to Verification IR.
5. The Dafny emitter and its helper preamble.
6. Dafny, Boogie, and the configured SMT solver.
7. Runtime guards at every unverified boundary.
8. Every `extern` contract and every explicit `assume`.
9. The digest implementation used for freshness (§4.6).

`//@ extern` means *trusted*, not *verified*. The CLI MUST emit
`Proofs/audit-manifest.json` containing, for each entry: symbol, contract, source location,
declaring author, and reason. Unknown calls MUST NOT become externs automatically (S3).

Cross-file verified calls require proof linkage: callee source hash, contract hash, verifier
version, and verified status must all match the current build (S9, blocked on §4.4).

---

## 10. Translator assurance

The app's UI may go untested. The translator may not — a translator bug can emit Dafny that
verifies while misrepresenting the Swift.

Required suites, all gating merge:

| Suite | Purpose | Present? |
|---|---|---|
| Annotation attachment fixtures | placement, detachment, duplication, mixing | yes |
| Spec lexer/parser | precedence, binders, escaping, nesting | partial — asserts the wrong dialect (§4.2) |
| Raw IR snapshots | schema stability, determinism | partial |
| Typed IR snapshots | resolution stability | no |
| Negative: type errors | every `LSW3xxx` code reached | partial |
| Negative: unsupported Swift | every `LSW4xxx` code reached | partial |
| Golden Dafny output | byte-exact emission | no (no emitter) |
| Positive verification | correct examples verify | no |
| Negative verification | broken implementations fail | no |
| Mutation testing | meaningful source changes break proofs | no |
| Audit manifest | assumptions enumerated and matched | no |
| Freshness | source/contract/dependency/tool/Dafny staleness each detected | partial — dependency untestable (§4.4) |
| Determinism | two runs, different CWD, different locale, byte-identical | no |
| CLI contract | exit codes and JSON schema per command | no |

Mutation testing is the highest-value missing suite. Concretely: take the verified kernel,
apply a catalogue of semantic mutations (`<` → `<=`, swap loop bounds, drop the
correct-before-present ordering, off-by-one on the length check), and assert that **each one**
fails `dafny verify`. A mutation that still verifies is a proof that the contract is too weak,
and it is a merge blocker.

---

## 11. Toolchain and supply chain

### Swift

- Apple Swift 6.1.2, Xcode 16.4 (matches the local workspace).
- SwiftPM tools 6.1, language mode 6 — both declared correctly today
  (`Package.swift:1`, `swiftLanguageModes: [.v6]`).
- swift-syntax pinned `exact: "601.0.1"`, aligned to the compiler. Never float it
  independently of the Swift version.
- Products: `SwiftSyntax`, `SwiftParser`, `SwiftParserDiagnostics`, `SwiftDiagnostics`.
- `Package.resolved` committed — correct for an executable.
- swift-argument-parser optional; if adopted, pin exactly. The current 40-line hand-rolled
  parser (`main.swift:160-198`) is adequate and adds no dependency.

### Dafny

- Dafny 4.11.0, pinned exactly.
- The solver shipped with, or explicitly pinned for, that release.
- .NET 8 where the chosen distribution requires it.
- Verb commands (`dafny verify`), not legacy switches.
- CI MUST install from a **pinned release archive verified by SHA-256 checksum**. Not
  `brew install dafny`, not `latest`. Record the archive URL and checksum in
  `scripts/install-dafny.sh` so a supply-chain substitution fails loudly.

### Present locally

Swift 6.1.2 ✓, Xcode 16.4 ✓, XcodeGen 2.44.1 ✓, Node 24.4.0 ✓ (reference LemmaScript only).
**Dafny 4.11.0 ✗, .NET 8 ✗** — installing these is the first unblocking action for the whole
plan. Node is not a runtime dependency of `lemmaswift`.

### Actions

Every GitHub Action MUST be pinned to a full commit SHA with a trailing version comment.
Floating tags are mutable and are a supply-chain hole in a tool whose output is a trust claim.

---

## 12. CI pipeline

Two independent jobs. The translator and Dafny verification MUST NOT depend on the iOS app
bundle building.

**Job `toolchain` (ubuntu-latest and macos-14):**

1. Print Swift, Dafny, .NET, and solver versions into the log — first step, always.
2. `swift build` and `swift test` for the toolchain package.
3. Translator assurance suites (§10).
4. `lemmaswift gen-check --config lemmaswift.toml` — byte-diff, no working-tree mutation.
5. `lemmaswift check` freshness gate.
6. `dafny format --check Proofs`.
7. `dafny verify Proofs/dfyconfig.toml`.
8. `dafny audit Proofs/dfyconfig.toml`, with the assumption count asserted against an
   approved allowlist so a new `assume` cannot land unnoticed.
9. Determinism check: regenerate under a different working directory and `LANG`, byte-compare.
10. Upload generated artifacts, diagnostics JSON, and audit output as build artifacts.

**Job `example-app` (macos-14):**

XcodeGen + `xcodebuild build`. **Fix the drift check first (§4.9):** either commit
`example/Wordle.xcodeproj` and remove it from `.gitignore`, or drop the git-diff approach and
compare a regenerated project against a checksum. As written the check is decorative.

---

## 13. Versioning and compatibility

- The CLI follows semantic versioning. One `LemmaSwiftVersion.current` (§4.7).
- Raw IR, Typed IR, Verification IR, and the proof manifest each carry an independent integer
  `schemaVersion`, already present. A consumer MUST reject an unknown version rather than
  guess — already enforced for Raw IR at `SemanticResolver.swift:91-104`; extend to the rest.
- `specificationLanguageVersion` gates contract compatibility. A spec-language change that
  alters the meaning of an existing contract is a **major** version bump, no exceptions.
- Diagnostic codes are permanent. Retire a code by marking it obsolete; never reuse it.
- Emitter changes that alter byte output are minor bumps and MUST land with regenerated
  goldens in the same commit.
- Support policy: one Swift version and one Dafny version at a time, both named in the README.

---

## 14. Release gates

Named for the capability they unlock. These names are planning vocabulary and MUST NOT appear
in code, diagnostics, JSON, or `--help` (§4.1). Each gate's exit criterion is a command a
reviewer can run.

### Gate: Semantics frozen

Publish `Docs/SPEC_LANGUAGE.md`, `Docs/SUBSET.md`, `Docs/DIAGNOSTICS.md`. Resolve the SL1
decision (§4.2). Fix §4.1 and §4.7.

**Exit:** every accepted construct has exactly one documented verification meaning, every
other construct has a rejection code, and the diagnostic-catalogue test passes.

### Gate: Extraction (**reached**)

Frontend, annotation attachment, spec parser, Raw IR, diagnostics, `extract`, `info`.

**Exit:** small pure functions produce deterministic Raw IR and contract summaries. Met, with
the §4.2 dialect caveat.

### Gate: Scalar proof

Wire `SemanticResolver` → `VerificationLowerer` → a real `DafnyBackend.emit` → `DafnyRunner`
into a `check` command. Fix §4.8 and §4.10. Create `Proofs/` and make CI green.

**Exit:** `lemmaswift check` verifies one correct pure scalar function end-to-end against a
real Dafny 4.11.0, and a deliberately broken variant fails with a non-zero exit and a
readable message. This is the first moment the project makes a true verification claim.

### Gate: Sequences and loops

Loop constructs in Raw/Typed/Verification IR, statement-level annotation attachment for
`invariant`/`decreases`/`assert`, quantifiers in resolution and emission, enums and structs as
Dafny datatypes.

**Exit:** the eight kernel properties in §8 verify; the mutation suite (§10) reports every
mutant killed.

### Gate: Proof workspace

Reach `ProofWorkspaceGenerator` from the CLI. Implement reachability and real dependency
hashing (§4.4, §4.5). Unify verification-root selection (§4.3). Ship `gen`, `gen-check`,
`regen`, `check`, the manifest, and the audit manifest.

**Exit:** a clean checkout produces the full mirrored proof tree; a manual proof addition
survives a Swift source change; unrelated files are skipped; and stale, moved, or hand-edited
generated artifacts each fail with a distinct diagnostic code.

### Gate: Verified reducer

Refactor the Core transition to `(State, Action) -> (State, [Effect])`; add state and effect
datatypes and invariants.

**Exit:** state invariants and stale-response behaviour verify with no SwiftUI or platform
adapter in the Verification IR.

### Gate: Release hardening

Pinned checksummed Dafny install, SHA-pinned actions, determinism check, artifact retention,
real README, `SECURITY.md`, changelog, signed release artifacts.

**Exit:** a clean checkout on a machine that has never built this project reproduces the
identical verification result and the identical generated bytes.

---

## 15. Pull request sequence

Each PR establishes one inspectable boundary. Do not implement the pipeline in one change.

1. **Diagnostics cleanup** — remove milestone labels and `milestone` constants, unify the
   version constant, add the catalogue test. Small, mechanical, unblocks honest messaging.
2. **Spec language decision** — `Docs/SPEC_LANGUAGE.md`, SL1 parser, `--spec-dialect`
   compatibility flag, migrate the example's contracts.
3. **Install and prove Dafny works** — `scripts/install-dafny.sh` with checksum, fixed
   `dfyconfig.toml`, executable-resolution and version assertion in `DafnyRunner`, a
   hand-written `Proofs/` smoke file that actually verifies in CI.
4. **CI truthfulness** — split jobs, pin actions to SHAs, print versions, fix or delete the
   drift check, retain artifacts.
5. **Dafny emitter for the scalar fragment** + golden tests + `check` command. First real
   verification claim.
6. **Digest hardening** — CryptoKit/swift-crypto, NIST vectors.
7. **Reachability and dependency hashing** — unified verification-root selection, transitive
   closure, real `dependencyHash`, cross-file linkage.
8. **Workspace CLI** — `gen`, `gen-check`, `regen`, manifest, audit manifest, additions-only
   enforcement.
9. **Loops, quantifiers, datatypes** + the Wordle kernel + mutation suite.
10. **Pure reducer model** and reducer invariants.
11. **Release packaging** — README, SECURITY, changelog, signed artifacts.

PRs 1–4 are prerequisites for every downstream claim and should land before any new compiler
capability.

---

## 16. Definition of done for 1.0

- The Wordle app builds and runs unchanged.
- `lemmaswift extract` / `info` expose inspectable IR and contract summaries.
- `lemmaswift check` deterministically generates and verifies the Wordle kernel against a
  pinned Dafny 4.11.0.
- A deliberately broken scoring implementation fails verification, and every mutant in the
  mutation catalogue is killed.
- Unsupported Swift produces a source-located error with a stable `LSW####` code and an
  actionable next step, containing no internal roadmap vocabulary.
- Generated artifacts are byte-reproducible across machines, working directories, and locales,
  and are freshness-checked against source, contract, dependency, tool, and Dafny hashes.
- `dafny audit` reports only assumptions on the reviewed allowlist, each with a recorded
  reason.
- CI reproduces the full result from a clean checkout, with all tools pinned by checksum.
- README states the soundness promise and the trusted computing base verbatim from §1.3 and §9.

---

## 17. Open decisions needing an owner

| # | Decision | Recommendation | Blocks |
|---|---|---|---|
| 1 | SL1 vs. the LemmaScript dialect | SL1 (Swift-flavoured); LemmaScript deprecated behind a flag | §4.2, PR 2, all contract authoring |
| 2 | Commit `Proofs/` to git, or generate it in CI | Commit it — `.dfy` files hold hand-written proofs and are source | §5.8, CI design |
| 3 | Commit `example/Wordle.xcodeproj`, or replace the drift check | Commit it; a check that cannot fail is worse than none | §4.9 |
| 4 | Hand-rolled SHA-256 vs. CryptoKit/swift-crypto | CryptoKit + swift-crypto; the digest is in the trust base | §4.6 |
| 5 | Dafny install mechanism | Pinned release archive + SHA-256, never Homebrew | §11, §12 |
| 6 | Linux support for the toolchain job | Yes for the translator; Dafny job stays macOS until validated | §12 |
| 7 | Whether `Letter` is `0...25` (§8) or ASCII `65...90` (current example) | `0...25` — smaller domain, tighter obligations, faster solving | §8 |

---

## References

- [LemmaScript internal pipeline](https://github.com/midspiral/LemmaScript/blob/main/TOOLS.md)
- [LemmaScript 0.6 specification](https://github.com/midspiral/LemmaScript/blob/main/SPEC.md)
- [LemmaScript Dafny backend specification](https://github.com/midspiral/LemmaScript/blob/main/SPEC_DAFNY.md)
- [SwiftSyntax](https://github.com/swiftlang/swift-syntax)
- [Dafny 4.11 documentation](https://dafny.org/v4.11.0/)
- [Dafny 4.11.0 release](https://github.com/dafny-lang/dafny/releases/tag/v4.11.0)
