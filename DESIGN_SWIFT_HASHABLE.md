# Swift `Hashable` and keyed-collection semantics

> Historical implementation and future design: the current flat frontend does
> not translate `Set`, `Dictionary`, or record/enum equality. The stages below
> describe the previous verifier and proposed extensions. See
> [SUBSET.md](Docs/SUBSET.md) for current acceptance.

Status (2026-09-04): **Stage 0 and Stage 2 implemented; Stages 1 and 3–6 designed.**
[PR #47](https://github.com/midspiral/LemmaSwift/pull/47) landed the first collection slice —
`Set` and `Dictionary` on Dafny's native collections, with set elements and dictionary keys
limited to `Bool`, `Int`, `UInt8`, and `String` only under the `asciiNoCR` text profile (the one
whose equality is native sequence equality; §10). Stage 2 then admitted local
structs and enums, and the standard-library containers of keys, on **declaration-boundary
evidence** (section 10) rather than the compiler-bound artifact of Stage 1, which has no producer
yet. This document designs the path from there to evidence-based support for every Swift
`Hashable`, including conformances declared in extensions.

## 1. Problem statement

Swift permits any `Hashable` value as a set element or dictionary key. Dafny's native `set<T>` and
`map<K, V>` compare keys with Dafny equality. Those mechanisms agree only when the equality Swift
uses for the selected `Hashable` conformance agrees with the equality in the Dafny model.

That is not true for every valid Swift type:

```swift
struct UserKey: Hashable {
  let id: Int
  let label: String

  static func == (left: UserKey, right: UserKey) -> Bool {
    left.id == right.id
  }

  func hash(into hasher: inout Hasher) {
    hasher.combine(id)
  }
}
```

Swift treats two values with the same `id` as the same key. A Dafny datatype's structural equality
also compares `label`, so a native `map<UserKey, V>` would treat them as different keys. A verifier
using that translation could prove behavior that the Swift program does not have.

The goal is therefore not “accept every type spelled `Hashable`.” It is:

> Admit a key only from a closed modeled standard-library summary or compiler-bound evidence for
> the selected conformance, with a collection encoding whose key equivalence is the same as Swift's.

## 2. What must be preserved

| Concern | Swift meaning | Verification rule |
|---|---|---|
| Key identity | `==` from the selected `Equatable`/`Hashable` conformance | Prove it matches native Dafny equality, or carry it as an explicit witnessed relation. |
| Hash law | Equal values must feed the same values to `Hasher` in the same order | Verify the admitted `hash(into:)` model or record an explicit trust dependency. |
| Hash value | Randomly seeded and not stable across executions | Do not model numeric hash values or use them in contracts. |
| Conformance choice | May be synthesized, custom, conditional, inherited, imported, retroactive, or macro-generated | Preserve compiler-selected conformance identity, origin, substitutions, and dependencies. |
| Collection behavior | Membership and lookup use key equivalence; iteration order is unspecified | Model extensional contents only; make no order or performance claim. |

`StructuralEquality` alone is insufficient evidence. It can determine that LemmaSwift's model of a
nominal value is structural, but it does not prove that the type conforms to `Hashable`, identify
which conformance Swift selected, or establish that `hash(into:)` is compatible with `==`.

This design does not reproduce Swift's hash table implementation. A hash table is an optimization;
the proof-visible result is membership and key/value lookup under the right equivalence relation.

## 3. Evidence model

Conformance names are display data. The compiler-bound artifact proposed in
[DESIGN_SWIFT_GENERICS.md](DESIGN_SWIFT_GENERICS.md) supplies identities and provenance:

```text
HashableEvidence =
  builtin(typeID)
  | synthesized(conformanceID, componentEvidence)
  | verifiedCustom(conformanceID, equalityID, hashCompatibilityProofID)
  | trustedCustom(conformanceID, trustRecordID)
  | abstractRequirement(requirementID)
  | importedSummary(conformanceID, summaryHash)

KeySemantics =
  nativeStructural(typeTerm)
  | witnessed(equalityID, equivalenceProofID, hashCompatibilityProofID)
```

Every evidence record also carries its owner, declaring file/module, generic substitutions,
conditional requirements, dependent conformances, compiler version and flags, active `#if`
branches, imports, macro expansion hash, and compiler-expanded stored shape. The last item matters
for property wrappers because synthesis operates on backing storage. Missing or stale evidence
fails closed.

For a custom conformance, LemmaSwift needs both:

1. proof that `eq_K` is the equality Swift dispatches and is an equivalence relation; and
2. proof or explicit trust that `eq_K(a, b)` implies compatible hash input for `a` and `b`.

The first restricted hash model may record the ordered trace of supported `Hasher.combine` calls
and prove equal keys produce the same trace. Unsupported control flow, values, or hasher APIs are
rejected rather than approximated.

## 4. Two collection encodings

### Native structural lane

Use Dafny `set<K>` / `map<K, V>` only for a closed modeled standard-library scalar, or when
compiler-bound evidence establishes a structural conformance and every component's equality is
faithful. This is the small, efficient lane that landed for scalar keys in PR #47 and, in Stage 2,
for eligible local structs and enums.

Synthesis is the first automatic producer of compatibility evidence, not its definition. A custom
`==` may use this lane only after proving `SwiftEq(a, b) <==> DafnyEq(a, b)`; a synthesized outer
type is not compatible when one of its components has incompatible custom equality.

### Witnessed equality lane

Custom equality cannot parameterize Dafny's native map equality. Represent the finite collection
with entries unique under `eq_K`, and define membership, lookup, insertion, and removal through that
relation. The exact backend container—sequence, canonical key projection, or a proved wrapper—is an
implementation decision, but it must preserve Swift replacement behavior for equivalent keys.
Collection equality is then an explicit extensional predicate, not Dafny container equality.

The two lanes must expose the same backend-neutral collection operations. Choosing a lane is a
verified lowering decision, never a user option that can weaken semantics.

## 5. Extension and conformance resolution

“Support conformances in extensions” includes several different proof cases:

| Swift form | First sound treatment |
|---|---|
| Same-file `extension Key: Hashable {}` with compiler synthesis | Admit after the compiler identifies synthesis and all stored fields/payloads have structural evidence. |
| Local extension with custom `==` or `hash(into:)` | Select a lane only after both implementations and required laws verify. |
| Conditional `extension Box: Hashable where Element: Hashable` | Instantiate using compiler-provided substitutions and forwarded/concrete evidence. |
| Imported conformance | Require a versioned verified summary or explicit trust record. |
| Retroactive conformance | Preserve both defining module and conformance module; require the same evidence as an imported custom conformance. |
| Macro-generated conformance or witness body | Require the pinned macro-expanded compiler artifact. |

Textual extension-target matching is never sufficient. In particular, a source spelling cannot
prove which nominal or conformance won after imports, conditional compilation, and overload lookup.
Member-name scans also miss valid global operator witnesses; the compiler-selected witness is the
authority.

## 6. Current and target status

| Capability | Implemented now | This design's target |
|---|---:|---:|
| `Set` / `Dictionary` IR and Dafny emission | Yes (#47): literals, lookup, `keys`, membership, `count`/`isEmpty`, insert/remove/update, checked count growth | Retain |
| Fixed modeled scalar keys/elements | `Bool`, `Int`, `UInt8`; `String` under `asciiNoCR` only; plus `[K]`, `K?`, `Set<K>`, `[K: V]` of keys | Retain and expand from evidence |
| Local synthesized nominal `Hashable` | Yes, on declaration-boundary evidence (section 10) | Native structural lane |
| `String` keys under `unicodeNFC` / `grapheme` | No — refused, naming canonical equivalence | Witnessed lane over normal forms (section 10) |
| Custom `==` / `hash(into:)` | No | Verified witnessed lane |
| Conformance declared in an extension | Same-module `extension T: Hashable {}` with no members that witness | Compiler-bound, by case above |
| Conditional conformance | No | Forward substitutions and evidence |
| Generic `K: Hashable` algorithms | No | Abstract evidence after generic calls land |
| Imported or retroactive conformance | No | Verified summary or explicit trust |
| Set/dictionary iteration | No — its sound model is nondeterministic choice, staged separately | Separate design |
| `AnyHashable`, classes, bridging, `Float` keys | No | Separate designs |

Dictionary values do not need to be `Hashable`; they only need an otherwise verified value model.

## 7. Delivery stages

0. **Scalar collection foundation.** The closed built-in key set — `Bool`, `Int`, `UInt8`, and
   `String` under `asciiNoCR` — on native Dafny collections with fail-closed diagnostics.
   **Landed** in PR #47; `CollectionsEndToEndTests` is the evidence.
1. **Compiler-bound conformance artifact.** Record selected conformance identity, synthesis/custom
   origin, requirements, substitutions, imports, branches, and macro expansion; admit nothing new.
2. **Synthesized local values.** Admit eligible non-generic structs and payload/raw enums, including
   same-file extension synthesis, after cycle-safe recursive component and equality checks.
   **Implemented on declaration-boundary evidence** (section 10); to be re-based on the Stage 1
   artifact when one exists, without changing what is admitted.
3. **Conditional structural values.** Add modeled standard-library conditional conformances and
   local generic value types when every substituted component carries acceptable evidence.
4. **Verified custom conformances.** Add the witnessed lane, a restricted equality/hash language,
   equivalence and compatibility proofs, and explicit trust reporting.
5. **Generic `K: Hashable`.** Forward abstract evidence through compiler-bound generic calls and
   conditional extensions; never translate the requirement to Dafny `<K(==)>`.
6. **Cross-module evidence.** Version verified summaries before admitting imported or retroactive
   conformances. Design `AnyHashable`, reference identity, bridging, and floating-point keys
   independently.

## 8. Evidence gates

Every stage that admits a new key form requires:

- a Swift compiler fixture proving the selected conformance and witness origin;
- Typed/Verification IR round trips for identities, substitutions, and evidence;
- real Dafny verification of insert, replace, lookup, membership, removal, and equality;
- differential Swift/Dafny tests with equivalent-but-structurally-different keys;
- negative tests for custom equality/hash mismatch, missing evidence, stale summaries, ambiguous
  extension/global witnesses, legacy `hashValue`, property-wrapper backing storage, pairwise
  Swift-equal literal keys, conditional branches, imports, and macros; and
- a trust report that names every imported or assumed conformance law.

Hash values, iteration order, and performance never appear in the proof claim. No configuration
flag may turn an unproved conformance into an admitted key.

## 9. Open decisions

- Does the Stage 2 boundary's trusted-import list (`Swift`, `Foundation`) deserve a versioned
  summary of its own, or is the closed-world refusal of every other import the right shape until
  the compiler-bound artifact lands?

- Which compiler interface provides conformance identity and synthesized/custom witness origin?
- Which restricted Swift bodies are sufficient to verify custom equality and hash traces?
- Should witnessed collections use entry sequences or require a verified canonical key projection?
- Which conditional standard-library conformances should precede generic user-defined types?
- What summary format binds an imported conformance proof to its module interface and compiler?

## 10. Decision log

**Decided — Stage 2 ships on declaration-boundary evidence, the generics precedent**
(2026-09-02). The compiler-bound artifact of Stage 1 depends on a compiler interface
[DESIGN_SWIFT_GENERICS.md](DESIGN_SWIFT_GENERICS.md) still leaves open; generic free functions
were admitted meanwhile on what syntax-only extraction can see, with an import boundary and a
macro boundary that fail closed. Stage 2 takes the same route. A local struct or enum is a set
element or dictionary key exactly when, in the extracted module:

- it declares `Hashable` on its declaration or on a same-module extension, or is a payload-free
  enum (which Swift conforms on its own);
- no conformance beyond the closed marker set — `Equatable`, `Hashable`, `Sendable`, `Codable`,
  `CaseIterable`, and an enum's raw type — on its declaration or on an extension of it: the
  standard library supplies `==` and `hash(into:)` to every `RawRepresentable` (by `rawValue`)
  and defaults to `Strideable` and `OptionSet`, and a local protocol's extension can supply
  either, so a conformance that cannot be shown witness-free is refused;
- no declaration could be the compiler's witness instead of synthesis: no member `==`,
  `hash(into:)`, or `hashValue` in its body or in an extension of it (extensions resolved
  through the namespace, an alias followed to its target, and an extension whose target is not
  local — `extension Hashable` — counting for every type), no free `==` whose parameters spell
  the type, no generic free `==` — any of these is read as custom, fail closed;
- nothing could change its stored shape or add a witness unseen: the module contains no attribute
  or declaration macro that syntax-only extraction cannot expand — a property wrapper being the
  attribute that changes what synthesis hashes; a type under `#if`, and a generic one, are
  refused by type resolution before the key rule is reached;
- the module imports nothing but `Swift` and `Foundation` — the one **trusted premise**, and only
  together with the marker set above: the standard library's generic witnesses reach a local
  type through a protocol it conforms to, which the previous rule refuses, and Foundation
  declares none over arbitrary values; any other import could and is refused by name;
- every stored property and payload is itself a key, recursively, with a type met again during
  its own verdict assumed a key so recursive carriers pass the way they do for equality.

Standard-library containers of keys — `[K]`, `K?`, `Set<K>`, `[K: V]` — are keys too: their
synthesized conformances are structural and cannot be redefined. Each refusal names the reason.
The same witness scan now serves `==` expressions: a module-level `func ==(a: T, b: T)` had
slipped past the member-name check and been modelled structurally, the exact hole section 5
describes; it is closed.

The rule is one function on the type resolver reading one struct of module facts, with a
shared visiting set as its only state; it returns the reason or nothing, the convention every
other type rule uses.

**Corrected in review** (2026-09-04): the first cut stated the import premise without the
conformance condition and missed protocol-supplied witnesses. A `Hashable & RawRepresentable`
struct with a second stored field was admitted; Dafny proved a two-element set, Swift counted
one. A local protocol's extension default and an extension of an alias reproduced the same
mismatch. The marker-set rule, the alias-following extension scan, and the fail-closed reading
of non-local extensions are the fix; the counterexamples are tests, including a Swift-side check
that the `RawRepresentable` set really has one element.

What this evidence is not: proof of the compiler's selection. It is the closed-world reading of
the module's own text, sound under the premises above and refused outside them, and it is what
the Stage 1 artifact will confirm or replace one premise at a time.

**Noted — String keys under the text profiles** (2026-09-02). The text-profile ladder
([DESIGN_SWIFT_STRINGS.md](DESIGN_SWIFT_STRINGS.md)) admits `String` keys only under
`asciiNoCR`, where Swift's canonical-equivalence hashing is sequence equality; under the
normalizing profiles a String key belongs to the witnessed lane — a set or map of normal forms,
exact for membership, count, and equality but not for iteration, which yields the stored
spelling — and stays refused until that lane exists.

## 11. Primary references

- Swift: [`Hashable`](https://developer.apple.com/documentation/Swift/Hashable), [SE-0185 synthesis](https://github.com/swiftlang/swift-evolution/blob/main/proposals/0185-synthesize-equatable-hashable.md),
  [SE-0143 conditional conformances](https://github.com/swiftlang/swift-evolution/blob/main/proposals/0143-conditional-conformances.md), and
  [SE-0364 retroactive-conformance warnings](https://github.com/swiftlang/swift-evolution/blob/main/proposals/0364-retroactive-conformance-warning.md).
- Dafny 4.11: [sets and maps](https://dafny.org/v4.11.0/DafnyRef/DafnyRef#sec-collection-types)
  and [equality support](https://dafny.org/v4.11.0/DafnyRef/DafnyRef#sec-equality-supporting).
- LemmaSwift: [generic evidence roadmap](DESIGN_SWIFT_GENERICS.md) and [current subset](Docs/SUBSET.md).
