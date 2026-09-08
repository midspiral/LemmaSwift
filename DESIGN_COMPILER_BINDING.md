# Compiler binding and SourceKit boundary

Status (2026-09-08): **design proposal; no implementation yet.** This document answers
how SourceKit can reduce LemmaSwift's manual resolver work, and where SourceKit stops being
enough for sound verification.

The short answer is: use SourceKit/compiler evidence to stop guessing Swift bindings, but keep
LemmaSwift's proof admission checks. SourceKit can tell us what Swift resolved; it cannot tell us
what Dafny may soundly prove.

## 1. Current problem

`Resolution/` currently does two jobs:

1. It reconstructs Swift compiler decisions from syntax.
2. It decides whether those resolved meanings fit the LemmaSwift proof subset.

Only the second job is intrinsically LemmaSwift-specific. The first job grows brittle as soon as
Swift binding depends on imports, overloads, extensions, generics, active `#if` branches, or
selected protocol witnesses.

Today the hand-written pieces include:

| Current piece | Compiler decision it approximates |
|---|---|
| `RawDeclarationNamespace` | lexical declaration and type lookup |
| `CallableOverloadRules` / `CallableOwnerRules` | whether a callable name is ambiguous or owned by an admitted receiver |
| `StructuralConstructionAnalyzer` | whether a call is real memberwise construction |
| `VerificationReferenceCollector` | which declarations a verified root may reference |
| `GenericImportBoundary` / `GenericMacroBoundary` | whether imports or macros could have changed generic meaning |
| `CustomWitnesses` / `HashableBoundary` | whether Swift selected structural equality/hash behavior |

These are useful fail-closed checks, but they are still guesses about decisions Swift has already
made.

## 2. What SourceKit can reduce

SourceKit is valuable for reference and type binding. The useful outputs are not "proof facts";
they are compiler-backed IDs we can join to SwiftSyntax spans.

| Manual work today | SourceKit/compiler evidence | What becomes simpler |
|---|---|---|
| Resolve `foo`, `A.foo`, `Swift.Int`, and shadowing by walking local text | symbol USR, kind, module, and best declaration for a source location | `RawDeclarationNamespace` becomes a fallback instead of the main authority for bound files |
| Guess whether a call names a free function, static member, property, initializer, or dynamic member | cursor/symbol info for the callee location, including kind and dynamic/system flags where available | call resolution starts from the compiler-selected target |
| Infer expression and variable types from only explicit spellings | expression/variable type requests after type checking | type resolution can cross-check aliases and inferred types instead of accepting only local syntax |
| Scan references from Raw syntax for proof reachability | index-store occurrences keyed by USR | reachability can follow compiler references, then apply LemmaSwift admission rules |
| Refuse whole generic bundles with imports because imported overloads may exist | imported/system module identity and resolved references | generic import refusals can narrow to concrete unresolved or unverified bindings |
| Reproduce user-facing Swift diagnostics separately | compiler diagnostics and build settings | `check` can first confirm the same module type-checks under recorded flags |

This would remove a lot of "small Swift compiler" code from `Resolution/`. The resolver would
still have tables, but their job changes from "guess the target" to "look up the target stated by
the binding artifact and decide if it is admissible."

## 3. What SourceKit cannot replace

SourceKit should not be the whole verifier.

It does not decide:

- whether a resolved Swift declaration is in LemmaSwift's verified subset;
- whether Swift `String` behavior matches the active Dafny string model;
- whether `Int` operations need overflow, division, or range obligations;
- whether a loop invariant, precondition, or postcondition is strong enough;
- whether a protocol requirement carries the laws a proof uses;
- how a Swift operation lowers to Verification IR or Dafny.

It also is not enough, by itself, for every binding fact we need. SourceKit-LSP is designed for
editor requests, and its own README notes that global and cross-module results can be limited when
the project has not been built recently. Some useful LSP extensions are explicitly experimental.

Most importantly for `Hashable`, the public SourceKit request set gives symbol and type facts, but
does not expose a direct "which witness satisfies this conformance requirement" artifact. For that
lane, we still need a pinned complete-module compiler output such as SIL witness tables, the
type-checked AST, or a symbol graph.

## 4. Proposed architecture

Add a compiler-binding layer between Raw IR and semantic resolution:

```text
Swift source
  -> SwiftSyntax Raw IR
  -> BindingArtifact from SourceKit/sourcekitd/swiftc
  -> LemmaSwift semantic resolver
  -> Typed IR
  -> Verification IR
  -> Dafny
```

The binding interface should be tool-agnostic:

```text
BindingArtifact
  compiler          version, target, SDK, flags, active conditions
  inputs            source paths, source hashes, imports, module identities
  declarations      USR -> kind, qualified name, location, module, synthesized?
  references        source location -> referenced USR
  expressionTypes   source location -> compiler type
  selections        call/operator/initializer location -> selected declaration USR
  conformances      type USR + protocol USR -> requirement witnesses
  expansions        macro location -> expanded-source digest, when available
```

Different producers can fill different parts:

| Producer | Best use |
|---|---|
| SourceKit-LSP/sourcekitd | reference USRs, symbol kind, expression type, diagnostics, system/import identity |
| IndexStoreDB | cross-file references after an indexing build |
| `swiftc -emit-silgen` | `Equatable`/`Hashable` witness selection |
| `swiftc -dump-ast` | resolved references, overloads, initializers, active branches, synthesized nodes |
| `swiftc -emit-symbol-graph` | stable JSON inventory of symbols and conformance relationships |

The resolver should read the artifact through one internal API, not depend directly on SourceKit
or SIL text everywhere.

## 5. What changes in `Resolution/`

The goal is not to delete semantic analysis. The goal is to delete syntax-based guesses as each
artifact field becomes available.

| Area | After binding evidence exists |
|---|---|
| name lookup | use `references[location]` to get the Swift-selected USR |
| callable lookup | use `selections[callLocation]`, then check the selected callable is verified or trusted |
| type lookup | use compiler type identities, then map only supported types to `SemanticType` |
| reachability | start from compiler references, then keep LemmaSwift's proof closure rules |
| generic calls | read selected callee and substitutions instead of re-inferring from names |
| extension handling | read the selected member/conformance owner instead of matching target text |
| Hashable keys | read selected witnesses; admit only structural or separately verified witnessed equality |
| diagnostics | report missing/stale binding evidence as a refusal, never as a guessed success |

What stays:

- expression and statement subset rules;
- contract resolution;
- integer and string semantic profiles;
- equality/key admissibility;
- Verification IR construction;
- Dafny emission requirements;
- every proof obligation.

That is the important split: SourceKit reduces custom compiler-like work, not custom verifier work.

## 6. Staged delivery

1. **SourceKit spike.** For selected source files, collect symbol info and expression types at
   call/type-reference locations. Compare with current `RawDeclarationNamespace`, `CallableTable`,
   and `SemanticTypeResolver` decisions. No verification behavior changes.
2. **Reference artifact.** Store compiler/source hashes plus `declarations`, `references`, and
   `expressionTypes`. Bound modules use artifact lookups; unbound modules keep the current
   fail-closed syntactic path.
3. **Call selections.** Add selected callee/operator/initializer identities. Remove syntactic
   overload and memberwise-construction guesses for bound modules.
4. **Witness evidence.** Add `Equatable`/`Hashable` requirement witnesses from pinned compiler
   output. Rebase Hashable expansion on selected witnesses instead of `CustomWitnesses`.
5. **Generics.** Add substitutions and dependent conformance evidence, then lift the generic
   source-call refusal only when the artifact names the exact callee and substitutions.
6. **Delete fallbacks per lane.** Once a lane is required by the supported subset, remove its
   corresponding hand-written guess rather than keeping two sources of truth.

Each stage needs:

- positive fixtures where SourceKit/compiler evidence admits a case the manual resolver rejects;
- adversarial fixtures where missing or stale evidence fails closed;
- a test that the generated proof identity records the binding artifact version;
- no broad relaxation of the proof subset in the same PR.

## 7. Risks and handling

| Risk | Handling |
|---|---|
| SourceKit answers editor-shaped requests on incomplete projects | require matching source hashes and a successful type-checking build before using evidence |
| global index is stale or absent | treat missing references as no artifact, not as approval |
| SIL and AST dump formats change | isolate parser snapshots by compiler version; prefer symbol graph JSON where it is expressive enough |
| build configuration becomes part of verification | record SDK, target, flags, imports, active conditions, and compiler version in freshness |
| artifact and Raw IR disagree | join by location and USR; disagreement is a diagnostic |

## 8. Decision

Use SourceKit to reduce manual name, type, reference, diagnostic, and import-resolution work.
Do not rely on SourceKit alone for proof-critical witness evidence. The stable internal contract is
`BindingArtifact`; SourceKit, IndexStoreDB, and direct `swiftc` outputs are producers for different
fields.

This keeps the good part of SourceKit - "Swift already knows what this name means" - while keeping
LemmaSwift responsible for the part only it can do: "is this meaning sound to prove in Dafny?"

## 9. References

- SourceKit-LSP README: <https://raw.githubusercontent.com/swiftlang/sourcekit-lsp/main/README.md>
- SourceKit-LSP `symbolInfo` and build-options extensions: <https://raw.githubusercontent.com/swiftlang/sourcekit-lsp/main/Contributor%20Documentation/LSP%20Extensions.md>
- SourceKit protocol cursor/type requests: <https://raw.githubusercontent.com/swiftlang/swift/main/tools/SourceKit/docs/Protocol.md>
- Index store overview: <https://raw.githubusercontent.com/swiftlang/indexstore-db/main/Sources/IndexStore/Index%20Store.md>
