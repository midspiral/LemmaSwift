# Compiler-bound resolution

Status (2026-09-05): **design proposal; no implementation yet.** It answers the question
[DESIGN_SWIFT_GENERICS.md](DESIGN_SWIFT_GENERICS.md) and
[DESIGN_SWIFT_HASHABLE.md](DESIGN_SWIFT_HASHABLE.md) both leave open — which compiler interface
should produce the "binding artifact" — and plans the stages by which the resolver stops inferring
the Swift compiler's decisions from syntax and starts reading them. The trigger was a false proof
found in review of Hashable Stage 2 (section 1). Every number in this document was measured; the
commands are in the appendix.

## 1. Problem: the resolver guesses what the compiler decided

The toolchain is deliberately parse-only: swift-syntax gives structure, trivia (where the `//@`
annotations live), and precise spans, and a small local resolver decides types from the explicit
spellings the subset requires ([LEMMA_SWIFT_DAFNY_PLAN.md](Docs/LEMMA_SWIFT_DAFNY_PLAN.md) §5.2).
That was the right start: `lemmaswift check` runs on a directory of sources with no SDK, no build
settings, no dependencies, and produces the same proofs everywhere.

It has a limit, and the limit has now been reached twice. Wherever the meaning of a construct
depends on a decision the type checker makes — which declaration a name binds to, which overload
or initializer a call selects, which `==` witnesses a conformance, which `#if` branch is active —
the resolver reconstructs the decision from the module's text and fails closed where it cannot.
Each such reconstruction is a list of premises, and each premise is a place to be wrong:

- Hashable Stage 2 admitted a `Hashable & RawRepresentable` struct as a dictionary key because
  its premise "the standard library supplies no generic `==` applicable to a local type" was
  false: Swift's `==` for `RawRepresentable` compares `rawValue` alone. Dafny proved a two-element
  set; Swift counted one. A protocol-extension default and an alias-targeted extension reproduced
  the same false proof. Each was closed by a narrower premise (a conformance whitelist, an
  alias-following extension scan, a fail-closed reading of non-local extensions).
- Before that, a module-level `func ==(a: T, b: T)` slipped past the member-name scan, and `==` on
  the type was modelled structurally.
- Generic free functions ship behind an import boundary and a macro boundary — refusals whose
  only justification is that syntax cannot see what an import or a macro would have contributed.

The compiler has already made every one of these decisions, and states them on request.

## 2. What the compiler states

Three declarations, one command:

```swift
public struct Point: Hashable { public let x: Int; public let y: Int }
public struct Key: Hashable, RawRepresentable {
  public let rawValue: Int
  public let label: String
  public init?(rawValue: Int) { self.rawValue = rawValue; self.label = "" }
}
public protocol Keyed { var id: Int { get } }
public extension Keyed { static func == (a: Self, b: Self) -> Bool { a.id == b.id } }
public struct Tagged: Hashable, Keyed { public let id: Int; public let note: String }
```

`swiftc -emit-silgen` emits one `sil_witness_table` per conformance; following each `Equatable`
witness thunk to the function it calls gives the compiler's selection:

| type | selected `==` witness | what Stage 2's syntactic rule needed to conclude the same |
|---|---|---|
| `Point` | `Point.__derived_struct_equals` (synthesized) | six premises: no `==` anywhere, no foreign conformance, no attribute, no macro, no foreign import, components are keys |
| `Key` | the standard library's generic `== infix<A>` | the false proof; now "conforms to `RawRepresentable`" is refused by name |
| `Tagged` | `Keyed.==` from the protocol extension | the second counterexample; refused as a non-marker conformance |

The result is identical on Linux (`swift:6.3.3` in Docker) and macOS (Swift 6.1.2). On the
Wordle `Core` module — 19 files, 734 lines, importing `Combine` and `Foundation`, so it needs the
macOS SDK — the artifacts cost:

| artifact | time | size | what it carries |
|---|---|---|---|
| `-wmo -emit-silgen` | 0.25 s | 656 KB, 8,913 lines | 23 witness tables (`Equatable`×16, `Hashable`×3, `RawRepresentable`, `Identifiable`, `ObservableObject`, `Error`); 58 references to synthesized `__derived_*` witnesses |
| `-wmo -dump-ast` | 1.44 s | 840 KB | 2,192 implicit (synthesized) nodes, 719 resolved `declref_expr` nodes naming the bound declaration of every reference |
| `-wmo -emit-symbol-graph` | 0.25 s | 212 KB JSON | 146 symbols, 46 `conformsTo` relationships, `memberOf`, `requirementOf`; synthesized members flagged |

Note what the syntactic rule cannot see in that module: one type conforms to `RawRepresentable`
and one to `Identifiable`; the compiler names the exact `==` each uses.

## 3. Which interface

| interface | what it exposes | verdict |
|---|---|---|
| SourceKit-LSP | hover, definition, references, completion, semantic tokens, over the Language Server Protocol | **No.** Editor questions on possibly-incomplete code; nothing about witnesses, synthesized members, or selected initializers. |
| `sourcekitd` (`sourcekitd.framework`, `libsourcekitdInProc.so`) | cursor info (USR, resolved type, docs), structure, index, refactoring, macro expansion, diagnostics | **No, for evidence.** The same type checker, but the request set is editor-shaped: there is no request for "which declaration witnesses this requirement", and it is tuned to answer on broken code. Cross-platform, so platform was never the reason. |
| IndexStoreDB | symbol occurrences and relations (`conformsTo`, `overrideOf`, `calledBy`) | Useful for references; no witness selection; needs an indexing build. |
| `swiftc -emit-silgen` | `sil_witness_table` per conformance, each requirement's witness as a mangled function; synthesized witnesses named `__derived_struct_equals` / `__derived_enum_equals`; SILGen only, no optimization | **Yes — witnesses and conformances.** |
| `swiftc -dump-ast` | the type-checked AST: every `declref_expr` with the bound declaration, `implicit` synthesized declarations, active `#if` branches, expanded macros, selected initializers and overloads | **Yes — references and selections.** Debug format; parsed defensively and pinned to the compiler version. |
| `swiftc -emit-symbol-graph` | stable JSON: symbols with USRs, `conformsTo`/`memberOf`/`requirementOf` relationships, synthesized flags | **Yes — declaration inventory and conformance lists**, and the one stable-format artifact. |
| a compiler plugin | anything, at the cost of building against compiler internals | Not now; revisit if the AST dump proves too brittle. |

**Decision: bind to the pinned `swiftc` directly** — SIL for witnesses, the AST dump for resolved
references and selections, the symbol graph for the inventory — and not to SourceKit. SourceKit
would only ever have answered the editor-shaped subset of our questions, and everything it could
answer comes out of the same `swiftc` invocation.

## 4. The binding artifact

One JSON document per module, produced by `lemmaswift check` (or by `lemmaswift bind` for
inspection), stored beside the proofs and hashed into freshness:

```text
BindingArtifact
  compiler        version string, target, SDK identity, flags, active -D conditions
  inputs          every source path and digest, every import and the module it resolved to
  declarations    USR -> { kind, qualified name, location, synthesized?, attributes, activeBranch }
  references      location -> USR                       (from declref_expr / type repr nodes)
  conformances    (type USR, protocol USR) -> [ requirement USR -> Witness ]
  Witness         synthesized | explicit(USR, location) | derivedRaw | imported(module, USR)
  selections      call location -> callee USR           (initializers, overloads, static/instance)
  expansions      macro location -> expanded source digest
```

Rules that follow from the artifact:

- **A witness is evidence, not a premise.** A struct or enum is a set element or dictionary key
  when its `Equatable` and `Hashable` witnesses are `synthesized` and every component's are; the
  six premises of Hashable Stage 2 reduce to that one line. Any other witness is refused by name
  — `explicit(Keyed.==)`, `imported(Swift, RawRepresentable.==)` — with the same diagnostic code.
- **A reference is bound, not looked up.** Aliases, shadowing, the `Swift.` root, dotted lookup,
  and the initializer-set analysis for structural construction all become "the artifact says
  this location binds to this USR".
- **Missing or stale evidence fails closed.** No artifact, an artifact whose inputs no longer
  match, or an artifact from a different compiler: the resolver falls back to today's syntactic
  rules, which are already fail-closed, and the header says which evidence the proof was made
  under. A proof made with the artifact says so in its identity.
- **Never a second Swift inference engine** (the rule [DESIGN_SWIFT_GENERICS.md](DESIGN_SWIFT_GENERICS.md)
  states). As each compiler fact lands, the guessing code that reconstructed it is deleted, not
  kept as a parallel path.

## 5. What changes in the resolver

The resolver does two jobs; only one is the compiler's.

| today | after |
|---|---|
| `RawDeclarationNamespace` lexical lookup, alias and shadowing rules, the `Swift.` root rule | replaced by `references` and `declarations` |
| `CallableOverloadRules`, `CallableOwnerRules`, `StructuralConstructionAnalyzer` | replaced by `selections` |
| `CustomWitnesses`, `HashableBoundary` and its premise list, `NominalType.customEqualityReason` | replaced by `conformances` witnesses |
| `GenericImportBoundary`, `GenericMacroBoundary`, conditional-compilation refusals | replaced by `inputs`, `expansions`, and `activeBranch` |
| the equality and key verdicts, text-profile rules, overflow and division obligations, literal domains, loop and body-shape rules, the specification dialect, Typed IR construction, every diagnostic code | **stay** — this is the verifier, and the compiler has no notion of it |
| the swift-syntax frontend | **stays** — it owns the annotations and spans; the artifact is joined to it by location and USR |

Roughly a third of `Semantics/Resolution/` is inference that becomes thin adapters; the rest has
nowhere else to live. The plan's own requirement that `check` confirm the sources type-check
(§5.2 of the Dafny plan, unenforced today) is satisfied as a by-product: no artifact without a
successful `swiftc` run.

## 6. Platform and build context

- `swiftc` runs on Linux, macOS, and Windows; the artifacts are compiler flags, so they work
  wherever the compiler does. CI already verifies on Linux and macOS.
- A module type-checks only where its imports resolve. Pure-Swift modules — every `examples/`
  workspace — bind on Linux in the `swift:<version>` Docker image; the Wordle `Core` imports
  `Combine`, so it binds on macOS with the SDK. The build context (`-sdk`, `-target`, `-D`
  conditions, module search paths) becomes module configuration in `lemmaswift.toml`, and part of
  the artifact and of freshness.
- The binding does not touch the runtime Unicode problem: on Apple platforms the runtime is the
  OS's `libswiftCore`, chosen at deployment, and no compile-time artifact can know it. That needs
  the runtime-side check planned in [DESIGN_SWIFT_STRINGS.md](DESIGN_SWIFT_STRINGS.md).

## 7. Delivery stages

A. **Spike (one day).** Run the pinned `swiftc -wmo -emit-silgen` over the Wordle `Core` module
   and the `examples/` workspaces; extract `sil_witness_table` entries for `Equatable` and
   `Hashable`; classify each witness as `synthesized`, `explicit(name)`, or `imported`; compare
   with what `CustomWitnesses` concludes today on the same modules. Gate: every type the syntactic
   rule admits is `synthesized`; every counterexample from the Hashable review is `explicit` or
   `imported`; the two disagree only where the syntactic rule was conservative.

B. **Witness artifact.** `conformances` and `compiler`/`inputs` in the artifact; the key rule and
   the equality verdict read witnesses when the artifact is present and fall back otherwise; the
   proof identity records which. Gate: Hashable Stage 2's refusal tests pass through the artifact
   path with `CustomWitnesses` deleted for that path; a stale-artifact test fails closed; real
   Dafny proofs unchanged; CI produces the artifact on both platforms.

C. **Selections.** `selections` for initializers, overloads, and instance/static dispatch, plus
   `expansions` and `activeBranch`; delete `StructuralConstructionAnalyzer`, the overload rules,
   and the generics boundaries for bound modules. Gate: the generic-call refusals in
   [DESIGN_SWIFT_GENERICS.md](DESIGN_SWIFT_GENERICS.md) stage 3 lift for bound modules with
   compiler-provided target identity, per that design's own fixtures.

D. **References.** `references` and `declarations` replace the namespace's lexical rules; the
   local type resolver keeps deciding *which* `SemanticType` a bound declaration maps to. Gate:
   alias, shadowing, and `Swift.`-root tests pass with the syntactic rules deleted for bound
   modules; unbound modules unchanged.

Each stage lands as one PR with the evidence gate, the generics precedent for staging.

## 8. Risks

| risk | handling |
|---|---|
| SIL and AST-dump formats are compiler-internal and change between releases | the artifact records the compiler; parsers are snapshot-tested per supported compiler; an unsupported compiler yields no artifact and the fallback |
| build context grows the configuration surface | keep it to what `swiftc` needs (SDK, target, conditions, search paths), all recorded in the artifact |
| two sources of truth — syntax tree and artifact — must agree | join by location and USR; a location the artifact does not bind is a refusal, never a guess |
| a few seconds per check | measured: under two seconds for `Core`; SILGen alone a quarter second |
| an artifact produced by a different compiler than the proof's | the identity carries the compiler; freshness flips |

## 9. Non-goals

- Modelling the runtime's Unicode data (section 6).
- A second Swift type checker, or reusing SourceKit as one.
- Editor integration. If refusals should appear in Xcode or VS Code, a SwiftPM build-tool plugin
  that runs `check` and prints the existing `file:line:column` diagnostics gets there without
  SourceKit.

## 10. Open questions

- Should the artifact be produced by `check` on every run, or by a separate `bind` step whose
  output is committed beside the proofs like the `.dfy.gen` files?
- Which compiler versions are supported at once, and does a proof made under one remain fresh
  under another that produces an identical artifact?
- How much of the AST dump is worth parsing before a symbol-graph-plus-SIL combination covers the
  needed references?

## 11. Decision log

**Decided — bind to `swiftc`, not SourceKit** (2026-09-05). SourceKit was evaluated as the
interface both earlier designs named; it runs on every platform Swift does, so platform was not
the reason. The reason is what it exposes: editor questions, answered on possibly-incomplete code,
with no request for witness selection or synthesized members. `swiftc -emit-silgen`, `-dump-ast`,
and `-emit-symbol-graph` state the decisions we need, from the complete module, on Linux and
macOS alike; measured on the Wordle `Core` module at 0.25 s, 1.44 s, and 0.25 s.

**Decided — the syntactic rules stay as the fail-closed fallback, and are deleted per stage for
bound modules** (2026-09-05). A proof says in its identity whether it was made with the artifact.

## Appendix: reproduction

```sh
# witness selection for the three declarations in section 2
swiftc -module-name Core -emit-silgen Keys.swift | grep -A2 'sil_witness_table.*: Equatable'
# on Linux, from the toolchain's own runtime
docker run --rm -v "$PWD:/w" -w /w swift:6.3.3 swiftc -module-name Core -emit-silgen Keys.swift
# the Wordle Core module, whole-module, with the macOS SDK
swiftc -sdk "$(xcrun --show-sdk-path)" -target arm64-apple-macosx15.0 -module-name Core -wmo \
  -emit-silgen example/Sources/Core/**/*.swift -o core.sil
```
