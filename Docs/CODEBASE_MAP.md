# LemmaSwift codebase map

This is the orientation guide for returning to LemmaSwift after time away. It answers three
questions:

1. Where does a piece of behavior belong?
2. How does information move from Swift source to a proof?
3. Which edits are semantic decisions, and which are mechanical plumbing?

For the reasons behind the architecture, read [DESIGN.md](../DESIGN.md). For the exact supported
language, read [SUBSET.md](SUBSET.md). The implemented generic declaration boundary lives
in [DESIGN_GENERIC_FREE_FUNCTIONS.md](../DESIGN_GENERIC_FREE_FUNCTIONS.md); the broader Swift–Dafny
generic design lives in [DESIGN_SWIFT_GENERICS.md](../DESIGN_SWIFT_GENERICS.md). This map describes
the current working tree and was checked against it on 2026-09-04.

## The five-minute version

The product path is assembled in
[`CheckCommand`](../toolchain/Sources/LemmaSwiftCLI/CheckCommand.swift). The workspace controls the
outer transaction and invokes `CheckCommand.render` as its complete-module compiler callback:

```text
lemmaswift check
  └─ CheckCommand.run
       ├─ ProofWorkspaceGenerator.regenerate
       │    ├─ configuration and complete-module source collection
       │    ├─ CheckCommand.render(module)
       │    │    ├─ SwiftSourceFrontend.parse
       │    │    │    Swift text → RawSourceFile / RawExtractionBundle
       │    │    ├─ SemanticResolver.resolve
       │    │    │    Raw IR → TypedModule
       │    │    ├─ VerificationLowerer.lower
       │    │    │    Typed IR → VerificationModule
       │    │    └─ DafnyBackend.emissionPlan
       │    │         Verification IR → support + source-owned Dafny fragments
       │    └─ validate, plan, and atomically commit
       │         fragments → .dfy.gen + .dfy + manifest + dfyconfig.toml
       └─ DafnyRunner.verify
            dfyconfig.toml → Dafny 4.11.0 result
```

If only three facts stick:

- The frontend records syntax; semantic resolution decides what it means.
- Typed IR contains resolved Swift meaning; Verification IR contains the backend-neutral proof
  problem.
- The workspace owns files and freshness, while the Dafny backend owns emitted Dafny text. Neither
  should absorb the other's policy.

## Package boundaries

The SwiftPM package is [`toolchain/Package.swift`](../toolchain/Package.swift). Its dependencies
point inward; the CLI is the composition root.

| Target | Direct dependencies | Owns |
|---|---|---|
| `LemmaSwiftUnicode` | none | UAX #15 normalization and UAX #29 segmentation, the generated Unicode tables (16.0.0; segmentation also 17.0.0) with digests and fingerprints, cross-version segmentation stability |
| `LemmaSwiftCompiler` | Unicode | annotations/specification grammar, diagnostics, all three IRs, semantic resolution, text-profile admission, verification lowering |
| `LemmaSwiftHashing` | swift-crypto | SHA-256 source and artifact digests |
| `LemmaSwiftSwiftFrontend` | Compiler, Hashing, swift-syntax (`SwiftParser`, `SwiftSyntax`, `SwiftOperators`, `SwiftParserDiagnostics`, `SwiftDiagnostics`) | Swift parsing, operator folding, annotation attachment, declaration extraction, syntax eligibility, SwiftSyntax-to-Raw lowering |
| `LemmaSwiftDafny` | Compiler, Unicode | Verification IR emission (including the per-literal normalization/segmentation axioms) and the Dafny process runner |
| `LemmaSwiftWorkspace` | Compiler, Hashing | configuration, complete-module discovery, proof layout, additions-only merging, `_pure` slot scan, manifests, freshness, atomic writes |
| `LemmaSwiftCLI` | Compiler, Frontend, Dafny, Workspace | commands, options, input wiring, JSON and terminal output |

Two seams are intentional:

- [`SourceFrontend`](../toolchain/Sources/LemmaSwiftCompiler/Pipeline/SourceFrontend.swift) keeps
  swift-syntax out of the compiler core.
- [`DafnyModuleArtifactRenderer`](../toolchain/Sources/LemmaSwiftWorkspace/Rendering/DafnyArtifactRenderer.swift)
  lets the workspace request a rendered complete module without depending on the Dafny target.
  `CheckCommand` supplies the real backend as a closure.

## Stage-by-stage ownership

### 1. CLI, configuration, and module collection

[`LemmaSwiftCommand`](../toolchain/Sources/LemmaSwiftCLI/LemmaSwiftCommand.swift) is `@main` and
dispatches `extract`, `info`, `proof-paths`, `check`, `regen`, and `freshness`.

| Concern | Primary file |
|---|---|
| option grammar | [`CommandOptions.swift`](../toolchain/Sources/LemmaSwiftCLI/CommandOptions.swift) |
| paths, configuration lookup, and raw bundle extraction | [`CommandInputs.swift`](../toolchain/Sources/LemmaSwiftCLI/CommandInputs.swift) |
| end-to-end verification command | [`CheckCommand.swift`](../toolchain/Sources/LemmaSwiftCLI/CheckCommand.swift) |
| freshness command | [`FreshnessCommand.swift`](../toolchain/Sources/LemmaSwiftCLI/FreshnessCommand.swift) |
| `lemmaswift.toml` model and parser | [`LemmaSwiftConfiguration.swift`](../toolchain/Sources/LemmaSwiftWorkspace/Configuration/LemmaSwiftConfiguration.swift), [`ConfigurationParser.swift`](../toolchain/Sources/LemmaSwiftWorkspace/Configuration/ConfigurationParser.swift) |
| configured source discovery | [`Workspace.swift`](../toolchain/Sources/LemmaSwiftWorkspace/Discovery/Workspace.swift), [`VerifiedSources.swift`](../toolchain/Sources/LemmaSwiftWorkspace/Discovery/VerifiedSources.swift) |

A path passed to `check` selects its configured module, not an isolated file. Every source in that
module is parsed and remains part of proof provenance. Later,
[`VerificationReachability`](../toolchain/Sources/LemmaSwiftCompiler/Semantics/Resolution/Reachability/VerificationReachability.swift)
filters unrelated declarations while retaining the complete file and hash set.

### 2. Swift frontend

[`SwiftSourceFrontend.parse`](../toolchain/Sources/LemmaSwiftSwiftFrontend/SwiftSourceFrontend.swift)
is the public entry point. It always returns a `RawSourceFile`, even when parsing or extraction
recorded diagnostics.

The frontend responsibilities are:

| Job | Owner |
|---|---|
| parse Swift and fold standard operators | [`SwiftSourceFrontend.swift`](../toolchain/Sources/LemmaSwiftSwiftFrontend/SwiftSourceFrontend.swift) |
| walk declarations and preserve source order | [`DeclarationCollector.swift`](../toolchain/Sources/LemmaSwiftSwiftFrontend/Declarations/DeclarationCollector.swift), [`DeclarationScanner.swift`](../toolchain/Sources/LemmaSwiftSwiftFrontend/Declarations/DeclarationScanner.swift) |
| attach and validate `//@` comments | [`Annotations/`](../toolchain/Sources/LemmaSwiftSwiftFrontend/Annotations) |
| classify declaration syntax eligibility | [`EligibilityRules.swift`](../toolchain/Sources/LemmaSwiftSwiftFrontend/Eligibility/EligibilityRules.swift) |
| lower SwiftSyntax bodies to structured Raw expressions/statements | [`Syntax/BodyLowerer.swift`](../toolchain/Sources/LemmaSwiftSwiftFrontend/Syntax/BodyLowerer.swift) and its extensions |
| preserve token-level syntax and unsupported-node inventory | [`RawSyntaxBuilder.swift`](../toolchain/Sources/LemmaSwiftSwiftFrontend/Syntax/RawSyntaxBuilder.swift) |
| build structural signatures and type spellings | [`CallableSignatureBuilder.swift`](../toolchain/Sources/LemmaSwiftSwiftFrontend/Syntax/CallableSignatureBuilder.swift), [`TypeReferenceBuilder.swift`](../toolchain/Sources/LemmaSwiftSwiftFrontend/Syntax/TypeReferenceBuilder.swift) |
| convert SwiftSyntax positions to stable UTF-8 spans | [`SourceMapper.swift`](../toolchain/Sources/LemmaSwiftSwiftFrontend/Syntax/SourceMapper.swift) |

`RawSyntaxBuilder` and `BodyLowerer` are deliberately different. The first preserves source
fidelity for inspection and diagnostics. The second creates the structured tree the resolver will
actually verify. Semantic resolution never reparses Swift tokens.

### 3. Annotations and the specification dialect

The frontend decides which comment attaches where. The compiler core parses the contents of that
comment without depending on SwiftSyntax.

| Concern | Owner |
|---|---|
| directive vocabulary and parsed annotations | [`RawAnnotation.swift`](../toolchain/Sources/LemmaSwiftCompiler/Annotations/RawAnnotation.swift), [`AnnotationParser.swift`](../toolchain/Sources/LemmaSwiftCompiler/Annotations/AnnotationParser.swift) |
| specification lexer | [`SpecificationLexer.swift`](../toolchain/Sources/LemmaSwiftCompiler/Annotations/SpecificationLexer.swift) |
| expression grammar and precedence | [`SpecificationParser.swift`](../toolchain/Sources/LemmaSwiftCompiler/Annotations/SpecificationParser.swift), prefix/postfix form files |
| user-facing language reference | [`ANNOTATIONS.md`](ANNOTATIONS.md) |

Do not add a syntax alias in only the Swift frontend or only the specification parser. Executable
Swift bodies and `//@` expressions enter through different parsers and meet only during semantic
resolution.

### 4. Raw IR

[`IR/Raw/`](../toolchain/Sources/LemmaSwiftCompiler/IR/Raw) is Swift-shaped, unresolved, `Codable`,
and source-accurate.

The main types are:

- `RawExtractionBundle` and `RawSourceFile`: module input, provenance, schema, diagnostics, and the
  conservative flag for unexpanded declaration/body macro risk.
- `RawDeclaration`: a declaration, its selection, annotations, signatures, body, and eligibility
  issues.
- `RawCallableSignature`: callable parameters, result, effects, and ordered generic parameter
  names. Constraints and packs are eligibility refusals rather than silently erased semantics.
- `ParsedExpression` and `ParsedStatement` in `ParsedBody.swift`: structured syntax with no name or
  type resolution.
- `RawTypeReference`: the structural spelling of a type, including unsupported shapes.

Raw IR may say “the source wrote `x + y`” or “this enum case has an explicit expression after `=`.”
It must not decide which overload is called, what type an expression has, or what value Swift
infers for omitted enum raw values.

### 5. Reachability and semantic resolution

[`SemanticResolver`](../toolchain/Sources/LemmaSwiftCompiler/Semantics/SemanticResolver.swift) is the
public facade. [`SemanticResolverEngine`](../toolchain/Sources/LemmaSwiftCompiler/Semantics/Resolution/Engine/SemanticResolverEngine.swift)
owns the ordered resolution pass:

1. Validate Raw schema versions and adopt frontend diagnostics.
2. Apply module-wide generic macro and import boundaries.
3. Compute verification reachability from `//@ verify` roots.
4. Register nominal stubs so recursive type names can resolve.
5. Complete structs and enums.
6. Predeclare function signatures and register callable names.
7. Resolve contracts and bodies.
8. Return no `TypedModule` if any error exists.

The engine delegates nominal registration and completion to
[`NominalDeclarationStubs.swift`](../toolchain/Sources/LemmaSwiftCompiler/Semantics/Resolution/Types/NominalDeclarationStubs.swift),
[`StructDeclarationResolver.swift`](../toolchain/Sources/LemmaSwiftCompiler/Semantics/Resolution/Types/StructDeclarationResolver.swift),
and [`EnumDeclarationResolver.swift`](../toolchain/Sources/LemmaSwiftCompiler/Semantics/Resolution/Types/EnumDeclarationResolver.swift).
Enum associated-value completion is isolated in
[`EnumCaseDeclarationResolver.swift`](../toolchain/Sources/LemmaSwiftCompiler/Semantics/Resolution/Types/EnumCaseDeclarationResolver.swift).

The `Resolution/` tree is grouped by responsibility: `Engine/` orchestrates the pass, `Symbols/`
owns lookup tables, `Types/` owns type and nominal-shape rules, `Reachability/` selects the proof
closure, and `Support/` holds cross-layer lexical context, diagnostics, and reserved-name policy.
`Declarations/`, `Expressions/`, and `Statements/` resolve their corresponding syntax.

The semantic policy is split by subject:

| Subject | Primary owner |
|---|---|
| supported type spellings and validation | [`SemanticTypeResolver.swift`](../toolchain/Sources/LemmaSwiftCompiler/Semantics/Resolution/Types/SemanticTypeResolver.swift), [`SemanticTypeValidation.swift`](../toolchain/Sources/LemmaSwiftCompiler/Semantics/Resolution/Types/SemanticTypeValidation.swift) |
| nominal types, fields, enum cases | [`NominalTable.swift`](../toolchain/Sources/LemmaSwiftCompiler/Semantics/Resolution/Symbols/NominalTable.swift) |
| lexical declaration and call lookup | [`RawDeclarationNamespace.swift`](../toolchain/Sources/LemmaSwiftCompiler/Semantics/Resolution/Symbols/RawDeclarationNamespace.swift), [`CallableTable.swift`](../toolchain/Sources/LemmaSwiftCompiler/Semantics/Resolution/Symbols/CallableTable.swift) |
| function signatures and parameters | [`FunctionSignatureResolver.swift`](../toolchain/Sources/LemmaSwiftCompiler/Semantics/Resolution/Declarations/FunctionSignatureResolver.swift), [`FunctionParameterResolver.swift`](../toolchain/Sources/LemmaSwiftCompiler/Semantics/Resolution/Declarations/FunctionParameterResolver.swift), [`ResolvedFunctionSignature.swift`](../toolchain/Sources/LemmaSwiftCompiler/Semantics/Resolution/Declarations/ResolvedFunctionSignature.swift) |
| generic scope and source-call refusal | [`SemanticTypeResolver.swift`](../toolchain/Sources/LemmaSwiftCompiler/Semantics/Resolution/Types/SemanticTypeResolver.swift), [`CallableApplicationResolver.swift`](../toolchain/Sources/LemmaSwiftCompiler/Semantics/Resolution/Expressions/CallableApplicationResolver.swift) |
| import and unexpanded-macro boundaries for generics | [`GenericImportBoundary.swift`](../toolchain/Sources/LemmaSwiftCompiler/Semantics/Resolution/Declarations/GenericImportBoundary.swift), frontend [`DeclarationMacroScanner.swift`](../toolchain/Sources/LemmaSwiftSwiftFrontend/Syntax/DeclarationMacroScanner.swift), semantic [`GenericMacroBoundary.swift`](../toolchain/Sources/LemmaSwiftCompiler/Semantics/Resolution/Declarations/GenericMacroBoundary.swift) |
| lexical bindings and expression context | [`ExpressionContext.swift`](../toolchain/Sources/LemmaSwiftCompiler/Semantics/Resolution/Support/ExpressionContext.swift) |
| contracts and functions | [`ContractResolver.swift`](../toolchain/Sources/LemmaSwiftCompiler/Semantics/Resolution/Declarations/ContractResolver.swift), [`FunctionResolver.swift`](../toolchain/Sources/LemmaSwiftCompiler/Semantics/Resolution/Declarations/FunctionResolver.swift) |
| statements and control flow | [`StatementResolver.swift`](../toolchain/Sources/LemmaSwiftCompiler/Semantics/Resolution/Statements/StatementResolver.swift) |
| expressions, calls, construction, member access | [`Expressions/`](../toolchain/Sources/LemmaSwiftCompiler/Semantics/Resolution/Expressions) |
| structural struct construction | [`StructuralConstructionAnalyzer.swift`](../toolchain/Sources/LemmaSwiftCompiler/Semantics/Resolution/Types/StructuralConstructionAnalyzer.swift) |
| equality soundness | [`StructuralEquality.swift`](../toolchain/Sources/LemmaSwiftCompiler/Semantics/Resolution/Types/StructuralEquality.swift) |
| integer and String raw-enum rules | [`RawEnumResolver.swift`](../toolchain/Sources/LemmaSwiftCompiler/Semantics/Resolution/Types/RawEnumResolver.swift), [`RawEnumValueResolver.swift`](../toolchain/Sources/LemmaSwiftCompiler/Semantics/Resolution/Types/RawEnumValueResolver.swift) |
| set/dictionary key admission (`hashableIssue`) | [`SemanticTypeResolver.swift`](../toolchain/Sources/LemmaSwiftCompiler/Semantics/Resolution/Types/SemanticTypeResolver.swift) with [`StructuralEquality.swift`](../toolchain/Sources/LemmaSwiftCompiler/Semantics/Resolution/Types/StructuralEquality.swift) |
| set/dictionary literals, lookup, `keys`, membership, counts | [`LiteralExpressionResolver.swift`](../toolchain/Sources/LemmaSwiftCompiler/Semantics/Resolution/Expressions/LiteralExpressionResolver.swift), [`SequenceAccessResolver.swift`](../toolchain/Sources/LemmaSwiftCompiler/Semantics/Resolution/Expressions/SequenceAccessResolver.swift) |
| set/dictionary mutation statements | [`CollectionMutationResolver.swift`](../toolchain/Sources/LemmaSwiftCompiler/Semantics/Resolution/Statements/CollectionMutationResolver.swift) |
| text-profile policy: what `==`, `.count`, affixes, and literals mean per profile | [`VerificationTextProfile.swift`](../toolchain/Sources/LemmaSwiftCompiler/IR/Verification/VerificationTextProfile.swift), [`VerificationTextProfileLiterals.swift`](../toolchain/Sources/LemmaSwiftCompiler/IR/Verification/VerificationTextProfileLiterals.swift); applied in [`TextProfileRules.swift`](../toolchain/Sources/LemmaSwiftCompiler/Semantics/Resolution/Expressions/TextProfileRules.swift) |
| `Character` and the cluster APIs (`first`, `Array(s)`, slices, `contains`, `for c in s`) | [`TextClusterRules.swift`](../toolchain/Sources/LemmaSwiftCompiler/Semantics/Resolution/Expressions/TextClusterRules.swift), [`ForStatementResolver.swift`](../toolchain/Sources/LemmaSwiftCompiler/Semantics/Resolution/Statements/ForStatementResolver.swift) |
| string interpolation | [`InterpolationResolver.swift`](../toolchain/Sources/LemmaSwiftCompiler/Semantics/Resolution/Expressions/InterpolationResolver.swift) |
| Unicode algorithms and tables | [`LemmaSwiftUnicode/`](../toolchain/Sources/LemmaSwiftUnicode): `CanonicalNormalization`, `NormalizationTables`, `GraphemeSegmentation`, `SegmentationTables`, `StableSegmentation`; regenerated by `scripts/generate-unicode-tables.py` |
| selected-declaration dependency closure | [`VerificationReachability.swift`](../toolchain/Sources/LemmaSwiftCompiler/Semantics/Resolution/Reachability/VerificationReachability.swift), [`VerificationReferenceCollector.swift`](../toolchain/Sources/LemmaSwiftCompiler/Semantics/Resolution/Reachability/VerificationReferenceCollector.swift) |

[`DiagnosticSink`](../toolchain/Sources/LemmaSwiftCompiler/Semantics/Resolution/Support/DiagnosticSink.swift)
collects errors across collaborators. A resolver should diagnose and return `nil`; it should not
invent a fallback meaning merely to keep building a module.

### 6. Typed IR and verification lowering

[`IR/Typed/`](../toolchain/Sources/LemmaSwiftCompiler/IR/Typed) contains resolved Swift semantics:
every expression has a `SemanticType`, every call has a selected symbol and trust classification,
and operations that were implicit in Swift are explicit nodes. An admitted generic free function
carries its ordered parameter names on `TypedFunction`, while `SemanticType.genericParameter`
keeps each use scoped and opaque. Source calls to such functions do not enter Typed IR.

[`VerificationLowerer`](../toolchain/Sources/LemmaSwiftCompiler/Lowering/VerificationLowerer.swift)
translates that module to [`IR/Verification/`](../toolchain/Sources/LemmaSwiftCompiler/IR/Verification).
The split is:

| File | Lowers |
|---|---|
| [`VerificationLowerer.swift`](../toolchain/Sources/LemmaSwiftCompiler/Lowering/VerificationLowerer.swift) | modules, declarations, functions, contracts |
| [`VerificationLowerer+Expressions.swift`](../toolchain/Sources/LemmaSwiftCompiler/Lowering/VerificationLowerer+Expressions.swift) | expression variants |
| [`VerificationLowerer+Statements.swift`](../toolchain/Sources/LemmaSwiftCompiler/Lowering/VerificationLowerer+Statements.swift) | statement variants and loop forms |
| [`VerificationLowerer+TypeAndOperatorMapping.swift`](../toolchain/Sources/LemmaSwiftCompiler/Lowering/VerificationLowerer+TypeAndOperatorMapping.swift) | leaf types and operators |

Verification IR is backend-neutral but proof-oriented. It carries the selected integer model and
records proof-relevant decisions such as checked arithmetic obligations. It must not contain Dafny
names or text. `VerificationFunction.genericParameters` and
`VerificationType.genericParameter` preserve the generic declaration boundary without encoding a
Dafny-specific type characteristic.

### 7. Dafny backend

[`DafnyBackend`](../toolchain/Sources/LemmaSwiftDafny/Backend/DafnyBackend.swift) has two public
views of the same renderer:

- `emit(_:)` produces one flattened Dafny module, mainly for tests and embedding.
- `emissionPlan(_:)` is the product path. It returns shared support once, source-owned declaration
  fragments, and dependency metadata for the workspace.

| Concern | Owner |
|---|---|
| whole-module planning and datatype emission | [`DafnyBackend.swift`](../toolchain/Sources/LemmaSwiftDafny/Backend/DafnyBackend.swift) |
| function/lemma selection and contracts | [`DafnyFunctionPrinter.swift`](../toolchain/Sources/LemmaSwiftDafny/Backend/DafnyFunctionPrinter.swift) |
| executable statement form and call normalization | [`DafnyMethodPrinter.swift`](../toolchain/Sources/LemmaSwiftDafny/Backend/DafnyMethodPrinter.swift) |
| expression text | [`DafnyExpressionPrinter.swift`](../toolchain/Sources/LemmaSwiftDafny/Backend/DafnyExpressionPrinter.swift) |
| type text and integer refinements | [`DafnyType.swift`](../toolchain/Sources/LemmaSwiftDafny/Backend/DafnyType.swift), [`DafnyDatatypeValidity.swift`](../toolchain/Sources/LemmaSwiftDafny/Backend/DafnyDatatypeValidity.swift) |
| demand-driven helpers and checked operators | [`DafnyPrelude.swift`](../toolchain/Sources/LemmaSwiftDafny/Backend/DafnyPrelude.swift) |
| text operations by profile | [`DafnyTextPrinter.swift`](../toolchain/Sources/LemmaSwiftDafny/Backend/DafnyTextPrinter.swift) |
| text preludes: `UTF8Length`/`ConcatString`, the opaque `NFC` and `Clusters` summaries with per-literal axioms, and `IntToString`/`BoolToString` | [`DafnyTextPrelude.swift`](../toolchain/Sources/LemmaSwiftDafny/Backend/DafnyTextPrelude.swift), [`DafnyNormalizationPrelude.swift`](../toolchain/Sources/LemmaSwiftDafny/Backend/DafnyNormalizationPrelude.swift), [`DafnySegmentationPrelude.swift`](../toolchain/Sources/LemmaSwiftDafny/Backend/DafnySegmentationPrelude.swift), [`DafnyDescriptionPrelude.swift`](../toolchain/Sources/LemmaSwiftDafny/Backend/DafnyDescriptionPrelude.swift) |
| `_pure` slot naming for `function by method` | [`DafnyBackend.swift`](../toolchain/Sources/LemmaSwiftDafny/Backend/DafnyBackend.swift) (`pureSlotNames`); the pending-slot scan is the workspace's [`LogicalSlotScan.swift`](../toolchain/Sources/LemmaSwiftWorkspace/Generation/LogicalSlotScan.swift) |
| stable Swift-to-Dafny names | [`DafnyIdentifier.swift`](../toolchain/Sources/LemmaSwiftDafny/Backend/DafnyIdentifier.swift), [`DafnyResultName.swift`](../toolchain/Sources/LemmaSwiftDafny/Backend/DafnyResultName.swift) |
| declaration dependencies and source ownership | [`DafnyDependencyGraph.swift`](../toolchain/Sources/LemmaSwiftDafny/Backend/DafnyDependencyGraph.swift), [`DafnyEmissionPlan.swift`](../toolchain/Sources/LemmaSwiftDafny/Backend/DafnyEmissionPlan.swift) |

Backend output is deterministic. Do not introduce filesystem state, timestamps, locale-sensitive
formatting, or absolute paths into `Backend/`.

### 8. Proof workspace and freshness

[`ProofWorkspaceGenerator`](../toolchain/Sources/LemmaSwiftWorkspace/Generation/ProofWorkspaceGenerator.swift)
is a collect → render → validate → plan → commit pipeline. It does not write until every selected
module has planned successfully.

| Concern | Owner |
|---|---|
| source/proof path mapping | [`ProofPathMapper.swift`](../toolchain/Sources/LemmaSwiftWorkspace/Discovery/ProofPathMapper.swift) |
| generated and manual artifact planning | [`ProofArtifactPlanner.swift`](../toolchain/Sources/LemmaSwiftWorkspace/Generation/ProofArtifactPlanner.swift) |
| additions-only proof preservation | [`ProofAdditionsOnly.swift`](../toolchain/Sources/LemmaSwiftWorkspace/ProofAdditionsOnly.swift) |
| atomic writes | [`ProofWorkspaceCommitter.swift`](../toolchain/Sources/LemmaSwiftWorkspace/Generation/ProofWorkspaceCommitter.swift) |
| manifest schema and hashes | [`ProofManifest.swift`](../toolchain/Sources/LemmaSwiftWorkspace/Manifest/ProofManifest.swift) |
| stale-proof diagnosis | [`ProofFreshness.swift`](../toolchain/Sources/LemmaSwiftWorkspace/Freshness/ProofFreshness.swift) |
| module project file | [`DfyConfig.swift`](../toolchain/Sources/LemmaSwiftWorkspace/Rendering/DfyConfig.swift) |

The artifact roles are different:

- `.dfy.gen` is the exact generated baseline.
- `.dfy` is the proof Dafny reads; it may contain additions, but the generated baseline must remain
  an ordered subsequence.
- the shared support artifact contains helpers required by the whole configured module.
- `dfyconfig.toml` lists the module's exact Dafny inputs.
- the manifest ties those files to source, contracts, dependencies, tool version, and Dafny
  version.

`check` calls `regenerate()`, not `generate()`. Regeneration moves new generated text forward while
preserving valid human additions. Calling `generate()` intentionally leaves an existing manual
proof alone and is therefore not enough to prove changed source.

### 9. Dafny process boundary

[`DafnyRunner`](../toolchain/Sources/LemmaSwiftDafny/Runner/DafnyRunner.swift) turns a
`dfyconfig.toml` and an operation into a process result. Actual process management is behind
[`DafnyProcessLaunching`](../toolchain/Sources/LemmaSwiftDafny/Process/DafnyProcessLaunching.swift),
which keeps runner tests deterministic and free of real subprocesses. The runner publishes the
supported version for reporting but does not interrogate the installed executable; CI performs the
actual `dafny --version == 4.11.0` gate.

## The three IRs

The IR layers are intentionally repetitive because each is a serialized contract with a different
consumer.

| IR | Current schema | Answers | Must not contain |
|---|---:|---|---|
| Raw | 10 | What Swift syntax and annotations were present? | resolved names/types, inferred semantics |
| Typed | 14 | What does the admitted Swift program mean? | backend-specific names or Dafny text |
| Verification | 16 | What backend-neutral proof problem should be emitted? | SwiftSyntax, unresolved calls, Dafny text |

Schema constants live on `RawSourceFile`, `TypedModule`, and `VerificationModule` (the proof
manifest, schema 4, on `ProofManifest`). Change a schema version whenever its `Codable` shape or
encoded meaning changes. Update round-trip tests, this table, and [DESIGN.md §6](../DESIGN.md) —
the canonical copy — in the same change.

Source spans should survive every stage, and declaration symbol IDs should remain stable across
the resolved layers. If a later error cannot point back to Swift, the information was dropped too
early.

## Semantic code versus plumbing

When reviewing a large feature diff, separate these categories.

Semantic decisions normally live in:

- frontend eligibility when a SwiftSyntax shape cannot be preserved faithfully;
- semantic resolvers when a preserved shape needs name, type, overload, or Swift-language meaning;
- Verification lowering when a resolved Swift operation needs an explicit proof obligation;
- Dafny printers when choosing the exact mathematical encoding;
- workspace freshness/additions-only code when the proof artifact contract changes.

Mechanical plumbing normally includes:

- adding `Codable` fields or enum cases to the three IRs;
- copying a field through `VerificationLowerer`;
- classifying any node-local names while canonical `directChildren` supplies structural recursion;
- bumping schemas and round-trip expectations;
- fixture construction that accepts a new defaulted property.

The plumbing still matters for soundness, but it should not contain a second, slightly different
definition of the feature's semantics.

### Expression fan-out

`VerificationExpression.directChildren` is the canonical structural traversal.
[`DafnyVerificationAnalysis.swift`](../toolchain/Sources/LemmaSwiftDafny/Backend/DafnyVerificationAnalysis.swift)
uses it once for called-symbol and referenced-type collection, and result-name analysis uses it for
recursive descent. Adding an expression variant still requires auditing its semantic owners:

1. [`TypedExpression.swift`](../toolchain/Sources/LemmaSwiftCompiler/IR/Typed/TypedExpression.swift)
2. the appropriate semantic expression resolver
3. [`VerificationLowerer+Expressions.swift`](../toolchain/Sources/LemmaSwiftCompiler/Lowering/VerificationLowerer+Expressions.swift)
4. `VerificationExpressionKind` and its `directChildren` arm in [`VerificationExpression.swift`](../toolchain/Sources/LemmaSwiftCompiler/IR/Verification/VerificationExpression.swift)
5. [`DafnyExpressionPrinter.swift`](../toolchain/Sources/LemmaSwiftDafny/Backend/DafnyExpressionPrinter.swift)
6. [`DafnyMethodPrinter.swift`](../toolchain/Sources/LemmaSwiftDafny/Backend/DafnyMethodPrinter.swift), for executable normalization
7. [`DafnyResultName.swift`](../toolchain/Sources/LemmaSwiftDafny/Backend/DafnyResultName.swift), only when the node itself introduces a Dafny-visible name

Dependency discovery and statement-shape propagation no longer need node-by-node recursion edits.
The compiler makes `directChildren` exhaustive, and
[`VerificationExpressionTraversalTests.swift`](../toolchain/Tests/LemmaSwiftCompilerTests/VerificationExpressionTraversalTests.swift)
pins every current variant and its canonical child order;
[`DafnyExpressionAnalysisTests.swift`](../toolchain/Tests/LemmaSwiftDafnyTests/DafnyExpressionAnalysisTests.swift)
pins the shared node-local call and recursive type collection.

### Raw-value enums as a concrete trace

Raw enums illustrate the whole feature path without adding another subsystem:

```text
TypeDeclarations
  extracts the explicit case expression
      ↓
RawDeclaration.enumRawValue
  preserves written syntax; omitted remains nil
      ↓
RawEnumResolver / RawEnumValueResolver
  admits Int/UInt8 (and String under a profile that models ==),
  infers omitted values, validates uniqueness/range/domain
      ↓
TypedDatatype / TypedEnumCase / TypedExpressionKind
  carry raw type, resolved values, .rawValue, and Enum(rawValue:)
      ↓
VerificationLowerer
  copies the finite constructor/value mapping
      ↓
DafnyExpressionPrinter
  emits a total constructor match or a finite optional lookup
```

The semantic center is `RawEnumResolver`; the IR and walker edits around it are transport and
backend coverage.

## Where to make a change

| I want to change… | Start here | Expect to audit |
|---|---|---|
| annotation attachment or placement | Frontend `Annotations/` | compiler annotation model, `ANNOTATIONS.md`, frontend tests |
| specification syntax | Compiler `Annotations/` parser | shared conformance corpus, contract resolver, `ANNOTATIONS.md` |
| admitted declaration syntax | frontend declaration scanner and eligibility rules | Raw declaration schema, reachability, semantic declaration resolver |
| executable expression syntax | `BodyLowerer+Expressions.swift` | Raw expression, semantic expression resolver, both later IRs, backend walkers |
| statement/control-flow syntax | `BodyLowerer+Statements.swift` or `BodyLowerer+Switch.swift` | statement resolver, lowerer, method printer, end-to-end verification |
| supported type | `TypeReferenceBuilder` and `SemanticTypeResolver` | both type IRs, `DafnyType`, datatype validity, checked bounds |
| generic free functions | callable signature extraction and eligibility, then `FunctionSignatureResolver`, `GenericImportBoundary`, `GenericMacroBoundary`, and source-call refusal | scoped type variables, both later IRs, Dafny function/type printers, native verifier tests |
| generic constraints, calls, or owners | compiler-bound signature/reference evidence and declaration eligibility | canonical types, witnesses and conversions in both later IRs, Dafny encoding, adversarial tests, `DESIGN_SWIFT_GENERICS.md` |
| `Hashable` keys or conformance extensions | compiler-bound conformance evidence, `SemanticTypeResolver`, and `StructuralEquality` | collection IR/backend encoding, equality and hash-law evidence, imports/macros, native verifier tests, `DESIGN_SWIFT_HASHABLE.md` |
| call/overload behavior | `RawDeclarationNamespace`, `CallableTable`, signature and expression resolvers | reachability, dependency graph, label tests |
| struct or enum meaning | `SemanticResolverEngine`, `NominalTable`, focused resolver/analyzer | datatype IRs, equality, construction, backend datatype emission |
| integer semantics | `VerificationIntegerModel`, operator resolvers, lowerer | Dafny prelude/type validity, both profiles, `SEMANTIC_TRANSLATION.md` |
| emitted Dafny spelling | Dafny backend printer | golden/normalization tests, deterministic emission, Dafny verification and audit |
| proof file layout or preservation | Workspace generation | manifest/freshness, additions-only tests, generation drift |
| command behavior | CLI command file | usage text, exit status, workspace integration |

## Diagnosing a failure by symptom

| Symptom | First place to inspect |
|---|---|
| annotation attached to the wrong declaration or loop | Frontend `Annotations/` |
| valid Swift shape is reported unsupported during extraction | frontend `Eligibility/` and `Syntax/BodyLowerer*` |
| Raw JSON is missing or misrepresenting syntax | declaration scanners, signature/type builders, Raw IR |
| unknown name, ambiguity, wrong label, or type mismatch | semantic resolution tables and expression/declaration resolvers |
| unrelated application code blocks a selected proof | `VerificationReachability` and `VerificationReferenceCollector` |
| Typed IR is right but Verification IR is wrong | `VerificationLowerer*` |
| Verification IR is right but Dafny text is wrong | `LemmaSwiftDafny/Backend` |
| flattened test emission works but generated proof ownership is wrong | `DafnyBackend.emissionPlan`, dependency graph, Workspace generation |
| generated text is right but manual proof content is lost or rejected | `ProofArtifactPlanner`, `ProofAdditionsOnly` |
| freshness reports the wrong reason | `ProofManifest`, `ProofFreshness` |
| Dafny invocation, timeout, transcript, or version is wrong | `DafnyRunner` and `Process/` |

## Tests and checks

Tests mirror package boundaries:

| Target | Best for |
|---|---|
| `LemmaSwiftUnicodeTests` | UAX #15/#29 conformance over the vendored standard corpora, table fingerprints, the host-Swift segmentation gate |
| `LemmaSwiftHashingTests` | digest behavior |
| `LemmaSwiftSwiftFrontendTests` | Swift extraction, annotations, source diagnostics |
| `LemmaSwiftCompilerTests` | specification parsing, semantic and lowering IR behavior |
| `LemmaSwiftDafnyTests` | isolated rendering, validity obligations, injected runner behavior |
| `LemmaSwiftWorkspaceTests` | configuration, generation, additions-only preservation, freshness |
| `LemmaSwiftEndToEndTests` | Swift text through emitted or actually verified Dafny |

From the repository root, the usual confidence ladder is:

```sh
./scripts/swift-toolchain-build.sh
./scripts/swift-toolchain-test.sh
./scripts/swift-examples-build.sh
./scripts/lemmaswift-check.sh
./scripts/dafny-audit.sh
./scripts/build-example.sh # macOS/Xcode only; generates the Xcode project first
```

Use focused tests while iterating, but a feature is not complete merely because its resolver unit
test passes. A semantic feature should normally have:

- extraction evidence when new Swift syntax is involved;
- positive and negative semantic cases;
- Typed and Verification IR round trips when schemas change;
- emitted-shape assertions;
- at least one real Dafny verification when the proof encoding changes;
- documentation of both support and refusal boundaries.

[`scripts/check-modularity.sh`](../scripts/check-modularity.sh) is currently a debt report, not a
passing gate. It identifies large files and functions that make ownership harder to see.

## Similar names that are easy to confuse

| Name A | Name B | Difference |
|---|---|---|
| `RawSyntaxBuilder` | `BodyLowerer` | token/source-fidelity tree versus structured semantics input |
| `SemanticResolver` | `SemanticResolverEngine` | public result/error facade versus internal ordered pass |
| `DafnyBackend.emit` | `DafnyBackend.emissionPlan` | flattened test/embedding output versus source-owned product output |
| `ProofWorkspaceGenerator.generate` | `.regenerate` | preserve an existing proof verbatim versus merge current generated text forward; `check` uses regeneration |
| `.dfy.gen` | `.dfy` | generated baseline versus Dafny input that may contain additions |
| `example/` | `examples/` | Wordle application case study versus standalone translator/comparison corpus |
| `mathematical` | `swiftChecked` | unbounded executable integer model versus explicit Swift-width safety obligations |

## Documentation authority

| Document | Question it answers |
|---|---|
| [README.md](../README.md) | What is LemmaSwift and how do I run it? |
| this map | Where does the code live and how does a change propagate? |
| [DESIGN.md](../DESIGN.md) | Why is the architecture shaped this way, and what invariants protect soundness? |
| [DESIGN_GENERIC_FREE_FUNCTIONS.md](../DESIGN_GENERIC_FREE_FUNCTIONS.md) | What Stage 0 generic declaration support exists, and what does it refuse today? |
| [SUBSET.md](SUBSET.md) | What Swift is accepted or refused today? |
| [SEMANTIC_TRANSLATION.md](SEMANTIC_TRANSLATION.md) | What mathematical meaning is assigned to admitted Swift? |
| [ANNOTATIONS.md](ANNOTATIONS.md) | How are contracts and proof directives written? |
| [DESIGN_SWIFT_CHECKED.md](../DESIGN_SWIFT_CHECKED.md) | What evidence supports the checked-integer model? |
| [DESIGN_SWIFT_GENERICS.md](../DESIGN_SWIFT_GENERICS.md) | What generic semantics are proposed, where Swift and Dafny differ, and what remains unimplemented? |
| [DESIGN_SWIFT_HASHABLE.md](../DESIGN_SWIFT_HASHABLE.md) | When may Swift `Hashable` values soundly become Dafny set elements or map keys? |
| [DESIGN_SWIFT_STRINGS.md](../DESIGN_SWIFT_STRINGS.md) | What does each text profile prove about `String`, what does it trust, and what is the ladder? |
| [DIAGNOSTICS.md](DIAGNOSTICS.md) | What is the `file:line:column:` diagnostic format? |
| [GEN.md](../GEN.md) | What is implemented, what comes next, and how does LemmaScript alignment guide it? |
| [TALKTIMER_PAIN_POINTS.md](TALKTIMER_PAIN_POINTS.md) | What did the Talk Timer case study expose? |
| [LEMMA_SWIFT_DAFNY_PLAN.md](LEMMA_SWIFT_DAFNY_PLAN.md) | Historical context only; its old state snapshots are not current requirements |

When behavior changes, update the narrow authoritative document rather than repeating the same rule
everywhere. `README` should summarize and link; `SUBSET` owns the acceptance boundary;
`SEMANTIC_TRANSLATION` owns semantic detail; `DESIGN` owns architectural rationale.

## Current navigation debt

The map should make the existing debt visible rather than disguise it:

- Structural Verification-expression traversal is centralized, but reconstructive transforms such
  as executable normalization still require an exhaustive semantic switch. A future shared mapper
  could reduce that boilerplate without hiding evaluation-order decisions.
- [`SequenceAccessResolver.swift`](../toolchain/Sources/LemmaSwiftCompiler/Semantics/Resolution/Expressions/SequenceAccessResolver.swift)
  now resolves general member access such as enum `.rawValue`; its name understates its role.
- `SemanticResolverEngine` coordinates nominal discovery as well as the whole pass. Focused
  resolvers such as `RawEnumResolver` help, but more nominal policy can still be extracted.
- Typed and Verification IR repeat structurally similar trees. That repetition preserves clean
  stage contracts, but schema changes are correspondingly broad and need disciplined round-trip
  tests.
- Workspace planning is intentionally elaborate because it protects manual proofs and atomicity.
  Changes there should be evaluated as artifact-contract changes, not treated as ordinary output
  formatting.

These are refactoring targets, not permission to merge stages. The useful boundaries are the reason
a reader can determine where a verification claim was introduced.
