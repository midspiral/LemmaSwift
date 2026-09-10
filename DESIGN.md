# LemmaSwift Toolchain — Design

> Historical architecture: the detailed design below describes the pre-migration
> implementation, including its removed `toolchain/` package and custom resolver.
> It is retained as design context and a record of the behavior to migrate, not
> as a description of this branch's implementation or current test coverage.
> The current flat architecture and compiler-owned semantics are documented in
> [tools/README.md](tools/README.md) and [Docs/CODEBASE_MAP.md](Docs/CODEBASE_MAP.md).
> Full documented-subset parity is still incomplete; these migration notes do
> not weaken the historical subset's requirements.

How the toolchain is built and why it is built that way. This describes the design as
implemented on the historical tree identified below; its `file` citations may no
longer exist on this branch. The forward-looking
generation roadmap lives in [GEN.md](GEN.md), the checked-integer design audit lives in
[DESIGN_SWIFT_CHECKED.md](DESIGN_SWIFT_CHECKED.md), and the generic declaration boundary lives in
[DESIGN_GENERIC_FREE_FUNCTIONS.md](DESIGN_GENERIC_FREE_FUNCTIONS.md). The broader design for
generic calls, constraints, witnesses, owners, and the Swift/Dafny subtyping boundary lives in
[DESIGN_SWIFT_GENERICS.md](DESIGN_SWIFT_GENERICS.md). The older
[engineering plan](Docs/LEMMA_SWIFT_DAFNY_PLAN.md) is retained as historical context only.

Checked against the working tree on 2026-09-04 (commit `94fa85b`). Local Swift 6.3.3, Dafny
4.11.0 (`/opt/homebrew/bin/dafny`). The toolchain suite passed 392 of 393 tests on that host; the
one failure is the host-segmentation gate recorded in §12.

---

## 1. What the toolchain is

A command-line compiler that translates a restricted subset of Swift, plus contracts written
in `//@` comments, into Dafny, and then discharges those contracts with the Dafny verifier.

```text
Annotated Swift
  → Swift syntax frontend            (SwiftParser / SwiftSyntax)
  → annotation + specification parse
  → Raw IR                           Swift-shaped, unresolved, Codable
  → semantic + type resolution
  → Typed IR                         resolved, Swift semantics explicit
  → verification lowering
  → Verification IR                  language-neutral, backend-agnostic
  → Dafny emission                   deterministic text
  → proof workspace                  .dfy.gen + .dfy + manifest + dfyconfig.toml
  → dafny verify
```

### The promise the design protects

> Every Dafny obligation LemmaSwift emits is derived mechanically from the cited Swift source,
> under the assumptions named in the emitted header.

Every design decision below exists to keep that sentence true. A change that adds capability
but weakens it is a regression.

### Non-goals

- **Not a Swift compiler.** `swiftc` is assumed to have type-checked the input. The toolchain
  consumes syntax plus a narrow local resolution, not full Swift semantics.
- **Not a whole-app verifier.** SwiftUI, platform adapters, storage, clocks, randomness, and
  third-party SDKs are permanently outside the verified boundary.
- **Not a linter.** A construct is either in the subset with exactly one documented meaning,
  or it is a hard error with a source location.
- **Not a synthesiser.** Dafny is the sole authority on whether a proof holds.

---

## 2. Module structure

Seven SwiftPM production targets with a strictly inward dependency graph
([toolchain/Package.swift](toolchain/Package.swift)). swift-syntax is pinned `exact: "601.0.1"`
against Swift 6.1; language mode is Swift 6; platform floor is macOS 13.

| Target | Depends on | Owns |
|---|---|---|
| `LemmaSwiftUnicode` | — | UAX #15 normalization and UAX #29 segmentation over generated Unicode tables (16.0.0; segmentation also 17.0.0), with their digests and fingerprints |
| `LemmaSwiftCompiler` | Unicode | IR schemas, annotation/spec parsing, resolution, lowering, diagnostics, text-profile admission |
| `LemmaSwiftHashing` | swift-crypto | SHA-256 source and artifact digests (`SourceDigest`) |
| `LemmaSwiftSwiftFrontend` | Compiler, Hashing, swift-syntax | Swift → Raw IR |
| `LemmaSwiftDafny` | Compiler, Unicode | Verification IR → Dafny text, including the per-literal normalization/segmentation axioms; the Dafny process runner |
| `LemmaSwiftWorkspace` | Compiler, Hashing | Proof tree layout, generation, manifest, freshness, `dfyconfig.toml` |
| `LemmaSwiftCLI` | Compiler, Frontend, Dafny, Workspace | Argument parsing, command wiring, JSON output |

Two design consequences worth naming:

- **The core has no swift-syntax dependency.** IR, resolution, and lowering are pure data
  transforms over `Codable` values. A second frontend (or a second backend) plugs in without
  touching them — the seam is `SourceFrontend`
  ([toolchain/Sources/LemmaSwiftCompiler/Pipeline/SourceFrontend.swift](toolchain/Sources/LemmaSwiftCompiler/Pipeline/SourceFrontend.swift)).
  Its one dependency is the toolchain's own Unicode target, which is dependency-free.
- **The workspace does not depend on the Dafny backend.** It takes an injected
  `DafnyModuleArtifactRenderer`, so proof-tree machinery is testable without emitting real Dafny,
  and a second prover backend needs no workspace change. The renderer receives the complete
  configured module and returns source-owned fragments plus one shared support artifact.

### 2.1 Libraries

**Two external packages**, both pinned exactly, with `Package.resolved` committed.

[swift-syntax](https://github.com/swiftlang/swift-syntax), pinned `exact: "601.0.1"` (revision
`f99ae8aa`). The version tracks the Swift compiler — 601.x is the swift-syntax line for Swift
6.1 — and is never floated independently of it: the frontend reads a syntax tree the local
`swiftc` produced, so a mismatched parser would be reading a different language.

[swift-crypto](https://github.com/apple/swift-crypto), pinned `exact: "3.15.1"` — CryptoKit's
open-source, cross-platform sibling, supplying the SHA-256 behind `SourceDigest`. It is
confined to the `LemmaSwiftHashing` target so `LemmaSwiftCompiler` keeps no dependencies at
all; the digest stamps IR and proof manifests for freshness, and a standard implementation
replaces a hand-written compression loop a reader would otherwise have to trust.

Five of its products are used, all confined to `LemmaSwiftSwiftFrontend`:

| Product | Used for |
|---|---|
| `SwiftParser` | `Parser.parse(source:)` — the only entry point into Swift text |
| `SwiftSyntax` | Tree walking, `TokenSyntax` trivia (where `//@` comments live), and `SourceLocationConverter` for UTF-8 spans |
| `SwiftOperators` | Folding operator sequences with Swift's standard precedence table, so every infix expression carries Swift's own grouping (§3.1) |
| `SwiftParserDiagnostics` | `ParseDiagnosticsGenerator` — surfacing malformed Swift as LemmaSwift diagnostics rather than crashing |
| `SwiftDiagnostics` | The diagnostic model those come back in |

**Everything else is the Swift standard library, Foundation, or the toolchain's own code.**
Foundation use is deliberately unevenly distributed, and the distribution is the design:

| Target | Foundation | Why |
|---|---|---|
| `LemmaSwiftUnicode` | none | Tables and algorithms are pure standard library |
| `LemmaSwiftCompiler` | one file | Only `trimmingCharacters(in: .whitespaces)` in `AnnotationParser`. IR, resolution, lowering, and lexing are pure standard library |
| `LemmaSwiftHashing` | one file | `Data` at the swift-crypto boundary |
| `LemmaSwiftSwiftFrontend` | one file | Path handling |
| `LemmaSwiftDafny` — `Backend/` | **none** | The emitter is Foundation-free on purpose: no `Locale`, no `DateFormatter`, no locale-sensitive number or string formatting can reach the output, which is what makes I5 (byte-identical emission in any locale) structural rather than aspirational |
| `LemmaSwiftDafny` — `Runner/`, `Process/` | a few files | `Process`, `Pipe`, `FileHandle`, `TimeInterval` |
| `LemmaSwiftWorkspace` | throughout | `URL`, `FileManager`, `Data`, `JSONEncoder`/`JSONDecoder` — this target is the one that touches the disk |
| `LemmaSwiftCLI` | a few files | `FileHandle` output, `JSONEncoder`, `URL`; plus `Darwin`/`Glibc` behind `#if canImport` for `exit` |

(File counts are deliberately not recorded here; they drift with every feature. `grep -l
'import Foundation'` per target is the source of truth.)

**Tests use swift-testing** (`import Testing`, `@Test`, `#expect`) across every test target —
no XCTest. It ships with the toolchain, so it adds no package dependency.

**Deliberately not used**, each a standing decision rather than an oversight:

| Not used | Instead | Rationale |
|---|---|---|
| swift-argument-parser | hand-rolled parser ([CLI/CommandOptions.swift](toolchain/Sources/LemmaSwiftCLI/CommandOptions.swift)) | One fewer pinned dependency in a tool whose output is a trust claim; the CLI surface remains small and fixed |
| CryptoKit | swift-crypto, confined to `LemmaSwiftHashing` (§2.1) | CryptoKit is Apple-only; swift-crypto is the same API cross-platform. A hand-rolled SHA-256 was the earlier choice and was replaced: the digest is in the trusted computing base, and a standard, known-answer-tested implementation is less to trust than a handwritten compression loop |
| ICU / Foundation for Unicode | The toolchain's own UAX #15 and UAX #29 implementations in `LemmaSwiftUnicode`, over vendored, digest-pinned tables and conformance corpora | A proof's text claims must name the exact Unicode data they rest on; the host's ICU version is neither pinned nor visible. The tables and their fingerprints are part of the profile identity and therefore of freshness |
| A TOML library | Hand-written parser ([Configuration/ConfigurationParser.swift](toolchain/Sources/LemmaSwiftWorkspace/Configuration/ConfigurationParser.swift)) | `lemmaswift.toml` accepts one top-level `version` key and six module keys (`name`, `sourceRoot`, `proofRoot`, `integerModel`, `textProfile`, `sources`); and `dfyconfig.toml` is *rendered as literal text*, never encoded, so its bytes cannot shift under a library upgrade |
| A diff/merge library | `ProofAdditionsOnly` | The additions-only rule is a subsequence check, not a general diff, and it must have exactly the semantics I8 states |

**External binaries** the toolchain shells out to, not linked: Dafny 4.11.0 (which brings Boogie
and an SMT solver — all three are in the TCB, §8). XcodeGen ≥ 2.44.1 is a build tool for the
example app only; the toolchain itself builds with plain SwiftPM.

**The example app** ([example/](example/)) uses SwiftUI, Combine, and Foundation, targets
iOS 17, and builds under Swift 6 with `SWIFT_STRICT_CONCURRENCY: complete`. None of those
libraries appears in any verified path — they live in the `UI` and `Wordle` targets, outside the
`Core` module that `lemmaswift.toml` points at, which is exactly the trust boundary §8
describes.

---

## 3. Stage design

Each stage has one job, one output type, and one rule about what it refuses.

### 3.1 Swift frontend — `LemmaSwiftSwiftFrontend`

Parses with SwiftParser, folds operator sequences with SwiftOperators' standard table so every
infix expression carries Swift's own grouping, and lowers each preserved body directly into the
Raw IR's structured statement tree — so no later stage needs swift-syntax and no later stage
re-parses Swift. A fold error is recorded and recovered from; a selected body it touched is
refused rather than given an invented grouping.

Four things happen here and nowhere else:

1. **Annotation attachment.** `//@` comment blocks bind to exactly one construct or proof point.
   Three placements exist: `declarationLeading`, permanent `bodyPrefix`, and `statementLeading`.
   Declaration-leading and body-prefix clauses compose for the same declaration; loop clauses
   likewise compose before and inside a loop. At a nested boundary, the enclosing construct owns
   its body prefix, matching LemmaScript. Statement-leading carries inline `assert`/`assume`
   ([Annotations/RawAnnotation.swift](toolchain/Sources/LemmaSwiftCompiler/Annotations/RawAnnotation.swift)).
   Detached, duplicated, multiply-defined singleton, and malformed blocks are errors.
2. **Attachment rules.** Seven rules run in a fixed order and every violation is reported —
   validation never stops at the first failure, because an author fixing one misuse should see
   all of them in one run
   ([Annotations/AnnotationRules.swift](toolchain/Sources/LemmaSwiftSwiftFrontend/Annotations/AnnotationRules.swift)).
3. **Eligibility.** Whether an annotated declaration can be verified *at all* is decided here,
   before resolution, so the frontend fails closed with a precise reason rather than emitting
   IR the resolver would only reject later
   ([Eligibility/EligibilityRules.swift](toolchain/Sources/LemmaSwiftSwiftFrontend/Eligibility/EligibilityRules.swift)).
   Refused body syntax is a table keyed by swift-syntax node kind; both the keys and messages
   are user-visible output
   ([Syntax/RawSyntaxBuilder.swift](toolchain/Sources/LemmaSwiftSwiftFrontend/Syntax/RawSyntaxBuilder.swift)).
4. **Body lowering.** Each preserved body is translated from the operator-folded syntax tree
   into the structured `ParsedStatement` tree the resolver verifies
   ([Syntax/BodyLowerer.swift](toolchain/Sources/LemmaSwiftSwiftFrontend/Syntax/BodyLowerer.swift)).
   Recognition is by concrete node type, and every node the subset cannot express fails closed
   as a recorded lowering failure — surfaced only if the declaration is selected, so unverified
   code may contain what the subset cannot say. Because grouping comes from the standard
   operator table, precedence and associativity are Swift's by construction rather than a
   hand-maintained table's.

The frontend orders its diagnostics by UTF-8 offset. Later stages order theirs by
(file, offset, code, message) via `sortedForDeterminism()` — deliberately a *different*
contract, documented at
[Diagnostics/CompilerDiagnostic.swift](toolchain/Sources/LemmaSwiftCompiler/Diagnostics/CompilerDiagnostic.swift).

### 3.2 Specification parser — `LemmaSwiftCompiler/Annotations`

A real lexer and precedence-climbing parser over the contract grammar, not regex substitution:
nested expressions, precedence, quantifier binders, and implication all need structure. Specs
are parsed independently of the body and resolved later against the same symbol and type
environment, so a contract can never quietly mean something the body does not.

Precedence, lowest to highest: `<==>` · `==>` · conditional `?:` · `||` · `&&` · equality ·
ordering · additive · bitwise `&` · multiplicative · shift `<<`. The conditional, `==>`, and
`<==>` associate right — identical contract text has to build the identical tree here and in the
reference LemmaScript toolchain, or the same words would certify different propositions
([Annotations/SpecificationParser.swift](toolchain/Sources/LemmaSwiftCompiler/Annotations/SpecificationParser.swift)).

The grammar is versioned as `specificationLanguageVersion` on every Raw source file
(currently `"lemmaswift-spec-0.3"`), which is the compatibility gate for contract text. Version
0.2 adds typed `int`/`nat` quantifier binders, equality-alias normalization, and the shared
conformance corpus under `examples/Comparison`; 0.3 adds right-associative conditional
expressions.

### 3.3 Raw IR

Swift-shaped, source-accurate, no resolved semantics. `Codable`, versioned
(`RawSourceFile.schemaVersion == 10`), deterministic under encoding, inspectable via
`lemmaswift extract`, and composed of expression nodes rather than opaque strings
([IR/Raw/](toolchain/Sources/LemmaSwiftCompiler/IR/Raw/)).

Every declaration carries a stable `symbolID` (`Core::WordRules.attemptNumber(...)`), its
annotations, a `RawSelection` (`unannotated` / `contractOnly` / `selected` / `external`),
its body — both the verbatim token tree, for extraction fidelity, and the lowered
`ParsedStatement` tree the resolver verifies — and its eligibility issues. Enum-case declarations
also retain the lowered expression after an explicit raw-value `=`; inference belongs to semantic
resolution, not extraction. Nothing is dropped: an ineligible declaration is still emitted,
carrying the reasons it cannot be verified.

### 3.4 Semantic resolution → Typed IR

Owns the *meaning* of the subset
([Semantics/](toolchain/Sources/LemmaSwiftCompiler/Semantics/)). The facade is
`SemanticResolver`; the machinery is a set of small collaborators — `NominalTable`,
`CallableTable`, `SemanticTypeResolver`, `ExpressionResolver`, `StatementResolver`,
`ContractResolver` — sharing one `DiagnosticSink`.

Resolution order in `SemanticResolverEngine` is itself a design decision:

1. Validate the Raw schema version. An unknown version is rejected, never guessed.
2. Keep every source path and hash as module provenance, but restrict declarations to every
   `//@ verify` root plus reachable `//@ extern` callables and structs. Unrelated app declarations
   do not enlarge the verification subset
   ([VerificationReachability.swift](toolchain/Sources/LemmaSwiftCompiler/Semantics/Resolution/Reachability/VerificationReachability.swift)).
3. Register those reachable user-defined types **before** signatures, because a signature may
   name one.
4. Predeclare every selected or reachable external function **before** resolving any body, so a
   function may call one declared later or in another file — Swift declaration order does not
   constrain call order.
5. Resolve bodies and contracts against the same environment in source order.
6. Rejoin datatypes and callables into one declaration sequence: source files are path-ordered,
   while declarations inside each file are ordered by their UTF-8 source positions.

Key semantic commitments:

- **Swift integer typing stays bounded.** `SemanticType.boundedInteger(bits:signed:)` records the
  source type, and arithmetic carries `requiresOverflowCheck` and `requiresNonZeroCheck` flags.
  Verification lowering then attaches the configured module model: mathematical generation may
  abstract overflow while `swiftChecked` consumes the bounded facts as obligations
  ([IR/Typed/TypedExpression.swift](toolchain/Sources/LemmaSwiftCompiler/IR/Typed/TypedExpression.swift)).
- **An instance member is a function of its receiver.** The receiver becomes an ordinary
  leading parameter named `self`, typed as the enclosing verified struct or enum — a prover has
  no notion of a receiver. After ordinary lexical bindings, an unqualified stored or computed
  property resolves through that same `self`; locals retain Swift's shadowing precedence
  ([Declarations/FunctionSignatureResolver.swift](toolchain/Sources/LemmaSwiftCompiler/Semantics/Resolution/Declarations/FunctionSignatureResolver.swift),
  [Expressions/InstanceDispatchResolver.swift](toolchain/Sources/LemmaSwiftCompiler/Semantics/Resolution/Expressions/InstanceDispatchResolver.swift)).
- **A struct is a datatype.** Structs whose every stored property resolves become
  `TypedDatatype`. A field whose type the subset does not admit drops the whole type rather than
  producing a datatype missing a field a body could still mention.
- **A raw enum is still a finite datatype.** For admitted `Int`, `UInt8`, and (under a text
  profile that models `==`) `String` raw types, resolution computes and validates the complete
  case/value bijection. `.rawValue` is a total projection and `Enum(rawValue:)` is a finite
  failable lookup — by the profile's equality for `String`; neither operation permits a value
  that is not one of the enum's constructors to masquerade as an enum value.
- **Text has a profile, and the profile owns the decisions.** `VerificationTextProfile` answers
  every admission question — is this literal in the domain, what does `==` mean, what does
  `.count` mean, are affix queries and `Character` available — and the resolver and backend ask
  it rather than testing the case. The four profiles and what each proves are in
  [DESIGN_SWIFT_STRINGS.md](DESIGN_SWIFT_STRINGS.md).
- **A set or map key is admitted on evidence that its Swift equality is structural.**
  `SemanticTypeResolver.hashableIssue` is the one rule: fixed scalars, `String` under `asciiNoCR`
  only, containers of keys, and local nominals whose conformance the module's text shows to be
  synthesized ([DESIGN_SWIFT_HASHABLE.md](DESIGN_SWIFT_HASHABLE.md)).
- **A generic type parameter is declaration-scoped and opaque.** The implemented boundary is
  maintained in [DESIGN_GENERIC_FREE_FUNCTIONS.md](DESIGN_GENERIC_FREE_FUNCTIONS.md); broader
  semantics and sequencing live in [DESIGN_SWIFT_GENERICS.md](DESIGN_SWIFT_GENERICS.md). An
  unconstrained generic is
  admitted only on a verified free function, and every type parameter must occur in a value
  parameter so generated Dafny companion calls can infer it. Swift-source calls to generic
  declarations are refused until the frontend carries compiler-resolved identities; syntax-only
  lookup cannot exclude imported or implicit-standard-library competitors. A source bundle with
  explicit imports, attributes, or freestanding declaration macros also refuses generic
  verification. Constraints, parameter packs, `where` requirements, generic methods, generic
  externs, and equality on an unconstrained type parameter remain refused.
- **A callable name has one possible declaration.** If a selected or external callable shares its
  qualified name with any other extracted callable, the whole overload set is refused before
  reachability filtering. The verifier never substitutes its own dispatch for Swift's overload
  ranking.
- **Calls are classified, never assumed.** `TypedCallClassification` is `verifiedPure` or
  `trustedExternal`. There is no third case and no inference of trust.

A module is produced only when no error was recorded; warnings are tolerated, one error is not.

### 3.5 Verification lowering → Verification IR

Turns resolved Swift semantics into backend-neutral IR
([Lowering/](toolchain/Sources/LemmaSwiftCompiler/Lowering/), module schema version 16). The
module carries `VerificationIntegerModel` and `VerificationTextProfile`, so a backend cannot
accidentally emit a proof without knowing whether overflow safety is in scope or which model of
text the claims are made under. `VerificationDeclaration` keeps datatypes and
callables in the same mixed sequence as Typed IR, so lowering cannot discard their relative source
positions.

Lowering deliberately raises no diagnostics of its own today (the resolver has already refused
anything unrepresentable), but every step threads a `diagnostics` array so a step that later
learns to refuse something does not force six signatures to change.

### 3.6 Dafny backend — `LemmaSwiftDafny/Backend`

Maps Verification IR to Dafny 4 text. The mapping:

| Verification IR | Dafny |
|---|---|
| configured Swift module | one Dafny project and default top-level namespace; no per-file wrapper |
| declaration sequence | same Swift source order across datatypes and callables; path order between files |
| integer in `mathematical` | native `int`; ordinary arithmetic is native and no generated range clauses are added |
| integer in `swiftChecked` | `int` + an `In<Type>` ghost predicate; executable arithmetic uses `AddInt64` / `SubtractInt64` / … helpers |
| division / remainder | truncation-toward-zero helpers; checked executable variants also carry Swift range and overflow conditions |
| sequence | `seq<T>`; subscripts use native `s[i]`, whose bounds obligation models Swift's trap |
| unconstrained generic free function | `function name<T>`; the type parameter stays opaque, and only backend-generated companion calls infer it |
| array element assignment | explicit `0 <= i < \|s\|` assertion, then native immutable update `s := s[i := value]` |
| append | native `s := s + [value]`; `swiftChecked` first asserts the new length fits `Int64` |
| top-level contract or invariant `a && b` | two ordered Dafny clauses; nested conjunctions remain expressions |
| optional | `datatype Option<T> = None \| Some(value: T)`; each implicit Swift promotion adds an explicit `Some` |
| enum | datatype with one constructor per case; exhaustive `switch` is `match` |
| raw-enum `.rawValue` | exhaustive constructor `match` returning the resolved integer or string literal |
| `Enum(rawValue:)` | finite conditional lookup returning `Option<Enum>`; String lookups compare by the profile's equality |
| `String` | `string` under the pinned `unicode-char = true`; what `==`, `.count`, and the affix queries mean is the text profile's decision — `asciiNoCR` states its domain as a per-element obligation, the other three restrict nothing and route `==`/`.count` through opaque trusted `NFC`/`Clusters` summaries or refuse them (SEMANTIC_TRANSLATION §6) |
| `Character` (`grapheme` only) | `string` carrying `\|Clusters(c)\| == 1` |
| `Set<E>` / `[K: V]` | native `set<E>` / `map<K, V>`; keys limited to types whose Swift equality is structural; `d[k]` is a membership-guarded `Option` (SEMANTIC_TRANSLATION §7) |
| struct | `datatype Name = Name(field: T, …)` |
| function body that is one expression | `function` |
| imperative body without `pure` | `method … returns (res: T)`; `res'` when `res` would collide |
| imperative body with `//@ pure` | `function ... by method` whose logical body delegates to a bodyless `<name>_pure` slot the author defines as an addition, plus a deterministic companion lemma for authored postconditions |
| `//@ assert` / `//@ assume` | `assert …;` / `assume {:axiom} …;` |
| `//@ extern` | `function {:axiom}` with contracts and no body |

Six shape decisions carry weight:

- **Declaration shape preserves explicit purity.** A Dafny `function` is callable from a
  contract; a `method` is not. The emitter uses a method when an unmarked body requires statement
  form (`requiresStatementForm`), while an explicitly pure statement body becomes `function by
  method` — its logical body a generated call to a bodyless `<name>_pure` slot, so the file
  parses while the definition is pending and the open obligations are located errors
  (`LogicalSlotScan` in the workspace lists them before Dafny runs). Pure authored
  postconditions move to a fresh `<name>_ensures` companion lemma. The
  emitter rewrites the early-return shape Swift is actually written in
  — `if cond { return a }; return b` — into an `if/then/else` expression when every path in the
  taken branch returns
  ([Backend/DafnyStatementShapes.swift](toolchain/Sources/LemmaSwiftDafny/Backend/DafnyStatementShapes.swift)).
- **Method results follow source-aware LemmaScript naming.** A statement-form value-returning
  method uses the out-parameter `res`, freshened to `res'` when a parameter, local, specification
  binder, or referenced declaration already owns `res`. Source returns emit as `return expression`;
  a tail call to another method is the exception because Dafny requires a statement-form call.
- **Nested method calls preserve Swift evaluation order.** Executable calls that Dafny requires
  in statement position are lifted into fresh `callResultN` temporaries from left to right.
  Generated branches retain `&&`/`||` short-circuiting, and method-valued loop conditions remain
  inside the iteration so their postconditions are available to the source body.
- **Top-level conjunctions become clauses.** `requires`, `ensures`, and invariants flatten only
  their outer `&&` spine, left to right. Conjunctions below an implication, quantifier,
  disjunction, or negation remain inside that expression. Generated type obligations follow the
  same one-fact-per-clause shape.
- **Declaration order is authored order.** Typed and Verification IR store a single tagged
  declaration sequence instead of independent datatype and function arrays. The Dafny backend
  renders that sequence directly, including when a function and a datatype are interleaved.
- **Support is demand-driven and single-owner.** `DafnyPreludeRequirements` accumulates only the
  integer types, checked operators, truncating arithmetic, `Option`, and text support the module
  used — the profile's concatenation and length functions, the opaque `NFC` and `Clusters`
  summaries with one axiom per literal the module spells, and the `IntToString`/`BoolToString`
  renderings — then renders them in sorted order into one `__LemmaSwiftSupport.dfy`. Unused
  helpers never appear, source artifacts never repeat them, and the output stays byte-stable.

**Specifications are model-independent.** `DafnyExpressionPrinter.renderSpecification` emits
ordinary mathematical arithmetic in both profiles. Only executable expressions use checked
overflow helpers. Fixed-width bit operations remain fixed-width in both profiles.

**Trust is visible in the artifact.** Every trusted function is listed in its owning source
artifact under `TRUSTED, NOT PROVED — contracts taken as axioms:`, cross-file use is recorded by
the manifest dependency graph, and `assume` is emitted with `{:axiom}` so the choice is explicit
rather than a warning suppressed by the workspace's warnings-as-errors setting.

Determinism is a hard requirement (§5). It is achieved structurally: source files are sorted by a
total path-and-hash order, declarations use stable source positions with content-derived tie
breakers, and the Verification IR records that order explicitly. Emission therefore remains
byte-identical without alphabetizing the program.

### 3.7 Proof workspace — `LemmaSwiftWorkspace`

Module roots are declared explicitly in `lemmaswift.toml`, never inferred from Xcode groups:

```toml
version = 1

[[modules]]
name = "Core"
sourceRoot = "example/Sources/Core"
proofRoot = "example/Proofs/Core"
integerModel = "mathematical"
```

Output mirrors the source tree deterministically. Each source that owns an emitted declaration
produces two artifacts:

```text
example/Sources/Core/…/WordGameAttemptRules.swift
  → example/Proofs/Core/…/WordGameAttemptRules.dfy.gen   generated, never hand-edited
  → example/Proofs/Core/…/WordGameAttemptRules.dfy       the verified artifact; hand-editable

example/Proofs/Core/__LemmaSwiftSupport.dfy              generated shared helpers
example/Proofs/Core/dfyconfig.toml                        exact owned `.dfy` input list
```

Collection reads every Swift file under a configured module root — or exactly the files and
subdirectories a module's `sources` list names, and nothing else — before rendering. The frontend
parses that complete set and keeps every path/hash as provenance. Semantic resolution then admits
all `//@ verify` roots, their reachable trusted callables, and transitively referenced struct
shapes; an unannotated or contract-only callee remains an error, while an unrelated unsupported
app declaration is outside the proof model. Lowering, name allocation, declaration-shape
analysis, and dependency construction run once over the resulting module graph. Only then does
emission partition top-level declarations by their single owner. A source proof is therefore not
expected to verify alone; its module project is the verification unit. Configured modules always
receive separate project files, including when their proof roots share or nest under a parent.

Generation runs in three phases, and the split is the whole point:

| Phase | File | Rule |
|---|---|---|
| **Collect** | `Discovery/VerifiedSources.swift` | Read complete configured modules; refuse a source claimed by two modules |
| **Plan** | `Generation/ProofArtifactPlanner.swift` | Render the module, validate declaration/output ownership, decide source pairs, support, config, and manifest bytes — **reads, never writes** |
| **Commit** | `Generation/ProofWorkspaceCommitter.swift` | The only writer; source/support/config writes are atomic and the manifest is committed last |

Because planning is pure with respect to the filesystem, an additions-only violation or compiler
failure anywhere surfaces before the first byte of the run is committed. Commit writes each file
atomically and writes the manifest last; an I/O failure can therefore leave complete new artifacts
behind, but never a fresh-looking manifest for a partial project.

**Additions-only merge.** A hand-written `.dfy` must be a supersequence of its `.dfy.gen`: every
generated line must still be present, in order. `ProofAdditionsOnly.validate` checks that;
`merge` uses the *previous* `.dfy.gen` as a merge base to carry manual proof text forward onto
freshly generated text
([ProofAdditionsOnly.swift](toolchain/Sources/LemmaSwiftWorkspace/ProofAdditionsOnly.swift)).
Deleting or reordering generated text fails the build.

**Command model** (library API on `ProofWorkspaceGenerator`):

| Operation | Behaviour |
|---|---|
| `generate()` | Regenerate `.dfy.gen`; seed `.dfy` from it only when absent; never overwrite an existing `.dfy` |
| `genCheck()` | Plan and compare without touching the working tree; report what would change |
| `regenerate()` | Three-way merge onto new generated text, preserving manual additions; fails loudly if the merge base is missing |

**Freshness** is a separate, prover-free recomputation of every hash in manifest schema 4
([Freshness/ProofFreshness.swift](toolchain/Sources/LemmaSwiftWorkspace/Freshness/ProofFreshness.swift)).
Backend-resolved executable/specification/type edges are collapsed through strongly connected
components before their transitive closures are recorded. The checker combines those stable
symbol identities with current source and contract hashes without re-inferring a graph from text.
Module records separately hash the complete compiler input set, generated support, exact config,
integer model, and text-profile identity (which carries the Unicode table fingerprints). A
workspace is fresh only when source artifacts, module artifacts, and the manifest's configured
ownership set all agree.

### 3.8 Dafny runner — `LemmaSwiftDafny/Runner`

Invokes Dafny as an argv array — never through a shell — with a timeout and file-backed output
capture to avoid pipe deadlock. The launcher is injected (`DafnyProcessLaunching`) so the runner
is testable without Dafny installed.

Executable resolution order: `LEMMASWIFT_DAFNY` → `PATH` → `/opt/homebrew/bin` →
`/usr/local/bin`. Operations are verb commands: `dafny format --check`, `dafny verify`,
`dafny audit`.

Dafny 4.11.0 is pinned in three independent places, and `DfyConfigGenerator.render` *throws* on
any other version — a proof that verified under a different prover version is not evidence about
this one.

---

## 4. The CLI

The synopsis below is `LemmaSwiftCommand.usage`, which `lemmaswift help` prints:

```text
lemmaswift extract     [options] <file-or-directory> ...   Raw IR as JSON
lemmaswift info        [options] <file-or-directory> ...   Contract summaries as JSON
lemmaswift proof-paths [options] <file-or-directory> ...   Source → proof path mapping
lemmaswift check       [options] [file] ...                The whole pipeline, then Dafny
lemmaswift regen       [options] [file] ...                The same rendering, without Dafny
lemmaswift freshness   [options]                           Do committed proofs still match?
lemmaswift version                                         Tool, Raw IR schema, Dafny target
```

Options: `--config <path>`, `--module <name>`, `--compact`; and for `check`: `--emit-only`,
`--timeout <secs>` (default 120), `--dafny-arg <arg>` (repeatable pass-through).

`check` is the command that makes a verification claim
([CLI/CheckCommand.swift](toolchain/Sources/LemmaSwiftCLI/CheckCommand.swift)). It requires a
configuration, regenerates module proof projects, reports each rendered artifact with its integer
model and text-profile identity plus the manifest path, prints any still-bodyless `_pure` slots as
a worklist, then runs Dafny once over each selected module's `dfyconfig.toml`. A pending slot does
not stop the run — the generated text still parses, so Dafny's own located errors are worth
seeing — but it does force a nonzero exit, so `check` cannot succeed while a definition is owed.
With no paths it selects the whole configured workspace. A path selects its owning module, but
does not shrink that module's semantic context or Dafny inputs to one file. It exits zero only
when Dafny proved every selected module project, printing `check: verified by Dafny 4.11.0.`
`--emit-only` (and `regen`) stop after emission. `freshness` is what a build gates on.

Exit-code contract: `0` success; `1` for malformed annotations (`extract`/`info` still print
inspectable JSON first), for no source carrying `//@ verify`, and for unproved obligations.

Argument parsing is a small hand-rolled parser
([CLI/CommandOptions.swift](toolchain/Sources/LemmaSwiftCLI/CommandOptions.swift)) rather than
swift-argument-parser: one fewer pinned dependency in a tool whose output is a trust claim.

JSON output is always `.sortedKeys` and `.withoutEscapingSlashes`, so `extract` output diffs
cleanly across runs.

---

## 5. Design invariants

These are what a reviewer checks before approving a change to the translator.

| # | Invariant | Enforced by |
|---|---|---|
| **I1** | Only constructs in the documented subset are accepted; anything else is a source-located error | `EligibilityRules`, `RawSyntaxBuilder.unsupportedKinds`, resolver refusals |
| **I2** | An unsupported construct is never skipped, approximated, or downgraded to a warning | one error anywhere ⇒ no module (`SemanticResolutionResult.succeeded`) |
| **I3** | Trust is declared by a human, never inferred. An unknown call never becomes an `extern`, axiom, or `assume` | `TypedCallClassification` has exactly two cases; `extern` is permitted only on bodyless protocol requirements |
| **I4** | Every IR node carries a source span that survives through Verification IR, so every refusal and every generated obligation can be attributed to Swift source | `SourceSpan` on every Raw/Typed/Verification node; located diagnostics ([Docs/DIAGNOSTICS.md](Docs/DIAGNOSTICS.md)) |
| **I4′** *(target, not yet met)* | A Dafny verification failure is translated back to the Swift operator it came from | not implemented: spans are not emitted as a line map or markers, so Dafny failures name generated text and support helpers — SWC-004 in [DESIGN_SWIFT_CHECKED.md](DESIGN_SWIFT_CHECKED.md), §12 |
| **I5** | Emission is a pure function of (Verification IR, emitter version) — byte-identical on any machine, directory, and locale | path-ordered sources and source-ordered `VerificationDeclaration`; demand-driven prelude; no timestamps, absolute paths, or machine identifiers in output |
| **I6** | Every trusted assumption is visible in the artifact | `TRUSTED, NOT PROVED` header block; `assume {:axiom}` |
| **I7** | A result is invalidated when source, contract, dependency, tool, or Dafny hash changes | `ProofManifest` + `ProofWorkspaceFreshnessChecker` |
| **I8** | A hand-edited `.dfy` is additions-only over its `.dfy.gen` | `ProofAdditionsOnly` |
| **I9** | Planning never writes; a failed run leaves the tree untouched | planner/committer split; `AtomicFileWriter` |
| **I10** | A consumer rejects an IR schema version it does not know, rather than guessing | `validateBundleSchema` |

**Reporting rule — the target.** A verification result should be reported no more strongly than:

> `Core` verified against its contracts under Dafny 4.11.0, subject to *N* assumptions.

**What is implemented today.** `check` prints `check: verified by Dafny 4.11.0.` with no
assumption count. Trust is visible, but per artifact rather than counted: every trusted
declaration is listed in its owning `.dfy.gen` header, `assume` is emitted as `assume {:axiom}`,
each profile's header sentence names the summaries it trusts, and the manifest records cross-file
use of trusted declarations. There is no machine-readable trust inventory to count against (§12,
audit manifest). Until that lands, the assumption-count sentence is a release gate, not a
current invariant: "verified" in output and documentation must be read together with the
header's `TRUSTED, NOT PROVED` block and profile sentence, and release notes must not quote a
bare "verified".

---

## 6. Data contracts

Four independently versioned schemas, so one can move without forcing the others. This table is
the canonical place the numbers are written; other documents link here rather than repeating
them.

| Schema | Version | Defined in |
|---|---|---|
| Raw IR | 10 | `RawSourceFile.schemaVersion` |
| Typed IR | 14 | `TypedModule.schemaVersion` |
| Verification IR | 16 | `VerificationModule.schemaVersion` |
| Proof manifest | 4 | `ProofManifest.schemaVersion` |
| Specification language | `lemmaswift-spec-0.3` | `SwiftSourceFrontend.specificationLanguageVersion` |

Source manifest rows carry five hashes, each answering a different staleness question:

- `sourceHash` — did the Swift file change?
- `contractHash` — did the `//@` lines change? (computed over trimmed `//@` lines only, so a
  body edit and a contract edit are distinguishable)
- `dependencyHash` — did a verified callee change?
- `generatedHash` — does the `.dfy.gen` on disk match what we would emit?
- `proofHash` — does the `.dfy` on disk match what we last recorded?

Each row also stores its owned declaration symbol IDs and backend-resolved transitive dependency
identities. Per-module records store complete source inputs, support/config paths and hashes, the
integer model, the text-profile identity, and the exact project input list. `toolVersion` and `dafnyVersion` remain at the
manifest level.

Generated text is normalised before hashing — CRLF folded to LF, exactly one trailing newline —
so a renderer's formatting habits cannot make an unchanged proof look stale.

---

## 7. Supported Swift subset

[Docs/SUBSET.md](Docs/SUBSET.md) is the single acceptance matrix and is not repeated here. In
one paragraph: free, static, and instance functions and computed properties on verified structs
and enums; standalone unconstrained generic free functions; `Bool`, `Int`, `UInt8`, `String`
under one of four text profiles, `Character` under `grapheme`, optionals, arrays, sets and
dictionaries with structurally-hashing keys, immutable structs and enums (payload-bearing, and
`Int`/`UInt8`/`String` raw enums) as datatypes; `let`/`var`, `if`/`guard`/`return`, exhaustive
`switch`, `while` and `for` over ranges, sequences, and (under `grapheme`) strings; string
literals in every Swift spelling, interpolation, and the text operations the profile admits;
inline `//@ assert`/`//@ assume`; calls between verified functions in one configured module,
including mutual recursion across files; quantifiers in contracts.

Everything else is refused with a distinct code and a source span — classes and actors,
initializers as proof obligations, effects, closures, `else if` chains, `repeat`, `try`/`throw`,
`defer`, casts, force-unwrap, generics outside the narrow admission, overload sets, custom `==`
where structural equality would be assumed, set/dictionary iteration, String keys under the
normalizing profiles, and so on. The refusal rules and their reasons are SUBSET's; the diagnostic format is
[Docs/DIAGNOSTICS.md](Docs/DIAGNOSTICS.md).

Two rules are worth stating here because they look like exceptions:

- **Text is admitted by profile, never approximated.** A Dafny `string` is a sequence of scalars;
  a Swift `String` compares by canonical equivalence and counts grapheme clusters. Each profile
  either proves the two agree on its domain (`asciiNoCR`), routes the Swift meaning through a
  named, versioned trusted summary (`unicodeNFC`, `grapheme`), or refuses the operation
  (`utf8Bytes` refuses `==` and `.count`). `Character` exists only where segmentation does.
- **`//@ decreases` is optional on a loop.** Dafny infers a measure for many loops; where
  inference fails, Dafny says so itself, which is a better message than a guess.

---

## 8. Trusted computing base

Everything a proof rests on that LemmaSwift does not itself check:

1. The Swift compiler result relied on before translation.
2. The Swift → Raw IR frontend.
3. Semantic and type resolution.
4. Lowering to Verification IR.
5. The Dafny emitter and its prelude.
6. Dafny, Boogie, and the configured SMT solver.
7. Runtime guards at every unverified boundary — the UI owns trimming, casing, Unicode, and
   conversion, and must check the kernel's preconditions before every call.
8. Every `//@ extern` contract and every `//@ assume`.
9. The freshness scheme — the choice of what is hashed and how staleness is decided
   ([Freshness/ProofFreshness.swift](toolchain/Sources/LemmaSwiftWorkspace/Freshness/ProofFreshness.swift))
   — together with the pinned third-party SHA-256 it rests on
   ([LemmaSwiftHashing/SourceDigest.swift](toolchain/Sources/LemmaSwiftHashing/SourceDigest.swift),
   swift-crypto 3.15.1, known-answer-tested in `LemmaSwiftHashingTests`).
10. Under `unicodeNFC` and `grapheme`, the toolchain's normalization and segmentation
    implementations and the vendored Unicode tables they run over — conformance-tested against
    the standard's corpora and named with their fingerprints in every header, but trusted, not
    proved in Dafny.

`//@ extern` means *trusted*, not *verified*.

---

## 9. Test strategy

Seven test targets, mirroring the stage boundaries, so a failure names the stage that broke:

| Target | Covers |
|---|---|
| `LemmaSwiftUnicodeTests` | UAX #15 and UAX #29 conformance over the vendored standard corpora, per supported version; table fingerprints; the host-Swift segmentation gate (§12) |
| `LemmaSwiftCompilerTests` | Spec grammar, Raw fixtures, semantic and lowering IR behavior, expression traversal, contract summaries |
| `LemmaSwiftHashingTests` | SHA-256 known-answer vectors and digest normalization |
| `LemmaSwiftSwiftFrontendTests` | Declaration extraction, annotation attachment, frontend diagnostics |
| `LemmaSwiftDafnyTests` | Backend emission units, range obligations, runner (injected launcher) |
| `LemmaSwiftWorkspaceTests` | Proof tree generation, drift, additions-only, configuration parsing, text-profile configuration and freshness |
| `LemmaSwiftEndToEndTests` | Swift text → Dafny text, and Swift text → a real Dafny verdict |

The end-to-end suite is the load-bearing one. Its coverage is organized by capability family,
each with emitted-shape assertions and, where the proof encoding is at stake, real Dafny
verification and refutation: both integer profiles and the checked matrix
(`SwiftCheckedVerificationTests`); sequences, quantifiers, control-flow shapes, method form and
result naming, typed binders and refinements, loop-clause placement, proof steps, structs,
declaration order, instance dispatch (`DafnyEmissionEndToEndTests` and neighbours); enums,
switches, and raw enums (`EnumSwitchEndToEndTests`); generic free functions and every boundary
they fail closed on (`Generic*Tests`); sets and dictionaries (`CollectionsEndToEndTests`); the
four text profiles and the higher text APIs, with Swift-differential fixtures
(`TextProfile*EndToEndTests`, `TextHigherAPIsEndToEndTests`, `TextErgonomicsEndToEndTests`);
the `_pure` slot (`PureSlotEndToEndTests`); positional contract calls; and cross-file name
isolation. `emissionIsDeterministic` asserts I5 directly.

`runsTheSharedSpecificationLanguageConformanceCorpus` checks LemmaSwift's parser against the
tool-neutral trees in `examples/Comparison/spec-language-conformance.json`.
`scripts/check-spec-language-conformance.mjs` runs LemmaScript's built parser against the shared
cases in the same file; LemmaSwift-only surface aliases are labeled explicitly rather than passed
off as common semantics.

`everyExampleHasAPinnedLemmaScriptPair` makes the alignment corpus reproducible: it requires every
standalone Swift example and generated proof to occur exactly once in
`examples/Comparison/pairs.json`, then checks the revision-pinned LemmaScript source and Dafny
snapshots against their recorded digests.

`normalizedDafnyPairsMatchReviewedGoldenSignatures` compares those generated artifacts without
creating another snapshot tree. Its token-aware normalizer removes only the manifest's documented
provenance, whitespace, and identifier mappings. A combined digest, token counts, and token edit
distance pin every other difference, including contracts, control flow, and the Phase 3 move of a
shared helper from a source fragment into module support.

`portedLemmaScriptProofAdditionIsExactAndAdditionsOnly` checks the companion `proofPorts` manifest
entries. The initial zero-renaming quantified-sequence lemma is stored only as a manual addition
in `IsSorted.dfy`: its upstream path and block digest are pinned, the generated file must not
contain it, and the ordinary Dafny workspace verification proves it. No upstream hand-written
`.dfy` snapshot is added.

The flat-tools branch groups related implementation code into a small set of stage-oriented
files. Responsibility boundaries, readability, reuse, and extensibility guide the organization.

CI ([.github/workflows/ci.yml](.github/workflows/ci.yml)) builds and tests the toolchain, builds
the standalone examples, checks generated-project drift, builds the example app, asserts
`dafny --version` is exactly 4.11.0, then runs `scripts/lemmaswift-check.sh` — `freshness` and a
full `check` (Dafny included) over both `lemmaswift.toml` and `examples/lemmaswift.toml`, failing
if regeneration changed any committed proof — and finally `dafny verify` and `dafny audit` over
the `example/Proofs/Core` and `examples/Proofs/LemmaSwiftExamples` projects. The other four
example modules (the `utf8Bytes`, `unicodeNFC`, `grapheme`, and struct-key workspaces) are proved
by that `check` run but are not in the standalone verify/audit scripts.

---

## 10. Worked example

[example/Sources/Core/…/WordGameAttemptRules.swift](example/Sources/Core/Features/WordGame/Core/Models/WordGameAttemptRules.swift)
is deliberately a single-rule proof owner. The surrounding `Core` module contains ordinary app
declarations outside the admitted subset; complete-module parsing keeps them as inputs, while
reachability keeps them out of this proof:

```swift
//@ contract The guess number shown to the player: one past the completed guesses, and
//@ contract never past the last allowed attempt.
//@ pure
//@ verify
//@ requires completed >= 0
//@ requires maximum > 0
//@ ensures \result >= 1
//@ ensures \result <= maximum
public static func attemptNumber(completed: Int, maximum: Int) -> Int {
  if completed >= maximum { return maximum } else { return completed + 1 }
}
```

emits (this is the checked-in `.dfy.gen`, with the source hash shortened):

```dafny
// Generated by LemmaSwift 0.1.0-dev. Do not edit.
// Module: Core
// Integer model: mathematical; Swift overflow safety not verified.
// Text profile: ascii-no-cr-1; text admitted as ASCII without CR; caller validation of that domain is trusted.
// Source: Features/WordGame/Core/Models/WordGameAttemptRules.swift (52fdbf79…)

function WordRules_attemptNumber(completed: int, maximum: int): int
  requires (completed >= 0)

  requires (maximum > 0)
{
  if (completed >= maximum) then
    maximum
  else
    (completed + 1)
}

lemma WordRules_attemptNumber_ensures(completed: int, maximum: int)
  requires (completed >= 0)
  requires (maximum > 0)
  ensures (WordRules_attemptNumber(completed, maximum) >= 1)
  ensures (WordRules_attemptNumber(completed, maximum) <= maximum)
{
}
```

The checked-in workspace explicitly selects `mathematical` and takes the default text profile, so
the generated proof follows the algorithm and states both its overflow limitation and its text
premise in the header. Changing the module to `swiftChecked`
would add `InInt64` boundary clauses and emit the executable addition as `AddInt64`; the author's
two postconditions would remain mathematical.

---

## 11. Extension points

- **A second prover backend.** Implement a module renderer over its backend IR and inject it as
  `DafnyModuleArtifactRenderer`. Nothing in Compiler or Workspace changes.
- **A second source language.** Implement `SourceFrontend` to produce Raw IR.
- **A new admitted type.** Add a `SemanticType` case, its lowering, its `DafnyType.spelling`,
  and its profile-sensitive semantic obligations. `integerPositions` must reach every nested
  checked integer, while restrictions unrelated to overflow must survive in both profiles.
- **A new directive.** Add an `AnnotationKind` case (the enum's order is public surface through
  `CaseIterable`), an attachment rule, a Typed/Verification statement or contract carrier, and
  an emitter shape.

---

## 12. Known gaps

Deliberately recorded rather than papered over. Each is a design commitment not yet paid for.

| Gap | Consequence | Where |
|---|---|---|
| **`genCheck()` has no CLI caller.** `freshness` is exposed and `check` regenerates before proving, but there is no non-mutating `gen-check` command | Users cannot ask the CLI to render and compare without writing; CI instead runs `check` and then rejects a proof-tree diff | CLI |
| **The audit allowlist has no attribution metadata, and `check` reports no assumption count.** CI pins every trusted declaration by path and name, while generated headers explain the trust boundary, but there is no machine-readable manifest with an author and reason; `check` prints a bare `verified by Dafny` | Review prevents an unnoticed new assumption, but cannot enforce ownership or rationale fields or report the count through the primary CLI | `scripts/dafny-audit-allowlist.txt`, `CheckCommand` |
| **The `grapheme` host-compatibility policy is undecided.** The profile is faithful to Unicode 16.0.0 and 17.0.0; the test suite checks the host Swift segments like one of them, and on Swift 6.3.3 it fails (neither matches on the whole corpus). Production `check` accepts `textProfile = "grapheme"` on any host | A `grapheme` proof made on an unmatched host is a claim about runtimes in the carried range, not that host; nothing enforces that at the CLI. Either a segmentation model matching every supported runtime is added and named in freshness, or `grapheme` fails closed outside an enforced supported set — see [DESIGN_SWIFT_STRINGS.md §12](DESIGN_SWIFT_STRINGS.md) | `LemmaSwiftUnicode`, `VerificationTextProfile` |
| **Verification failures have no Swift source map.** Spans survive Verification IR but are not emitted; Dafny reports the generated call and support precondition | Users must manually trace an obligation back to the source operator; see SWC-004 and I4′ | Dafny emission and runner |
| **Diagnostic codes are strings with no generated catalogue.** The format is written down ([Docs/DIAGNOSTICS.md](Docs/DIAGNOSTICS.md)) and every diagnostic is located, but codes such as `semantic.generics.call-unsupported` are not stable `LSW####` identifiers | A code can be renamed silently | throughout |
| **The documentation-site workflow uses floating action tags rather than commit SHAs.** | A substituted upstream action would not fail loudly | `.github/workflows/site.yml` |
| **No documentation-consistency test.** Schema numbers, the package graph, the CLI synopsis, and the sample transcript are copied into prose by hand | Each bump can leave a stale copy behind, which is how this document drifted before 2026-09-04 | `Docs/` |

Sequencing for closing these is in
[Docs/LEMMA_SWIFT_DAFNY_PLAN.md §14–15](Docs/LEMMA_SWIFT_DAFNY_PLAN.md). Checked-profile issues and
their validation evidence are detailed in [DESIGN_SWIFT_CHECKED.md](DESIGN_SWIFT_CHECKED.md).
