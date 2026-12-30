# Design: Opaque `Equatable`/`Hashable` Types (`LS-B16`)

> **Status:** Implemented  
> **Reference:** [SUBSET.md §Declarations and calls](SUBSET.md#declarations-and-calls)  
> **Implementation:** [`tools/src/Frontend/extract.swift`](../tools/src/Frontend/extract.swift), [`tools/src/Frontend/types.swift`](../tools/src/Frontend/types.swift), [`tools/src/Frontend/resolve.swift`](../tools/src/Frontend/resolve.swift), [`tools/src/Core/dafny.swift`](../tools/src/Core/dafny.swift), [`tools/src/Core/dafny-support.swift`](../tools/src/Core/dafny-support.swift)  
> **Tests:** [`tools/test-opaque-types.sh`](../tools/test-opaque-types.sh)

## 1. Motivation

In brownfield, comments-only verification of real Swift applications, many pure domain, security, and protocol algorithms carry **external or unmodeled identity/wrapper types** that the verified logic never inspects internally — it only passes them around, stores them in structs/enums, compares them with `==`/`!=`, or indexes `Set`/`Dictionary` collections by them.

Concrete examples from `Signal-iOS`:

- **`ChatFolder.contains(_:nowMs:)`** (`SignalServiceKit/ChatFolders/ChatFolder.swift:8-55`): pure 6-level inbox filter precedence over `Int64`/`UInt64`/enums — blocked solely because its stored `ChatFolderRecord` contains `let chatFolderId: Foundation.UUID`, which `contains` never reads.
- **`GroupMembership`** (`SignalServiceKit/Groups/GroupMembership.swift:11-55, 598-636`):
  - `canLocalUserLeaveGroupWithoutChoosingNewAdmin(localAci: Aci, fullMembers: Set<Aci>, admins: Set<Aci>) -> Bool`: pure set logic `Set([localAci]) != admins || Set([localAci]) == fullMembers` preventing admin-less group lockouts.
  - `hasProfileKeyInGroup(serviceId:)` / `canViewProfileKeys(serviceId:)` and `GroupMemberState` (`.invited(role:, addedByAci: Aci)`): dictionary lookup + exhaustive enum switch using `LibSignalClient.Aci` / `ServiceId` / `SignalServiceAddress` purely as opaque `Hashable` keys.
- **`CombinedFingerprints`** (`SignalServiceKit/Axolotl/CombinedFingerprints.swift:9-76`): safety-number QR verification (`checkAgainst(combinedFingerprints:) throws(MatchError)`) and Alice/Bob symmetry (`stringRepresentation()`). Its `Fingerprint` struct carries `let identityKey: LibSignalClient.IdentityKey`, which `checkAgainst` never touches.
- **`AttachmentLimits.validateMessageBodyProtos`** (`SignalServiceKit/Attachments/AttachmentLimits.swift`): pure quota arithmetic over structs holding opaque protobuf/ID handles.

In [DESIGN_STUB_MODULES.md](DESIGN_STUB_MODULES.md) (§4), `stubModules` was deliberately scoped to **unreached** imports: Rule 1 rejects any verified declaration that mentions a symbol or type from a stubbed module, so stubs cannot silently smuggle unverified types into proofs. When verified code *intentionally* manipulates an external type as an abstract value, LemmaSwift needs a separate, explicit, **`dafny audit`-visible** opaque-type mechanism.

---

## 2. Alternatives Considered

| Approach | Comments-only? | Sound & `dafny audit`-visible? | Scales beyond Foundation? | Verdict |
| --- | :---: | :---: | :---: | --- |
| **1. Hardcode individual types (`UUID`, etc.)** | Yes | Yes (fixed Foundation semantics) | No (cannot cover app/SDK types like `Aci`, `IdentityKey`) | **Good for `Foundation.UUID` only** |
| **2. Relax `stubModules` Rule 1 globally** | Yes | **No** — silently turns unreached shims into un-audited proof assumptions | Yes | **Rejected** |
| **3. Two-tier design: Built-in `Foundation.UUID` + Explicit Audited Opaque Types (`type {:axiom}`)** | Yes | **Yes** — compiler-checked protocol conformances + 1 `dafny audit` finding per user-declared opaque type | Yes | **Implemented** |

---

## 3. Design

### 3.1 Two-Tier Scope

1. **Tier A — Well-known Foundation value type (`Foundation.UUID`)**:
   - Modeled directly as `type SwiftUUID(==, !new)` in `__LemmaSwiftSupport.dfy` (emitted on demand via `DafnySupportNeeds`), analogous to `Foundation.Data` (`SwiftData`).
   - Supports passing, returning, storing in modeled structs/enums/optionals/arrays/tuples, `==`/`!=`, and `Set<UUID>` / `Dictionary<UUID, V>` keys.
   - Zero `dafny audit` findings, because `Foundation.UUID`'s 128-bit value semantics and total structural `Equatable`/`Hashable` behavior are fixed by Foundation.
   - Constructors/formatters with side effects or string parsing (`UUID()`, `UUID(uuidString:)`, `.uuidString`) remain unsupported unless separately modeled.

2. **Tier B — User-declared audited opaque types**:
   - Explicitly marks a non-generic external or unmodeled type (e.g. `LibSignalClient.Aci`, `LibSignalClient.IdentityKey`, `SignalServiceAddress`, `Foundation.URL`) as an abstract value type with a declared capability level.
   - Always lowers to a Dafny **`type {:axiom}`** declaration with `!new` (`type {:axiom} T(!new)` or `type {:axiom} T(==, !new)`) so `dafny audit` mechanically surfaces every opaque-type assumption.

### 3.2 Capability Levels

Every declared opaque type specifies one of three monotonically increasing capability levels:

| Capability | Dafny Declaration | Permitted in Verified Swift | Rejected (Fail-Closed) |
| --- | --- | --- | --- |
| `opaque` | `type {:axiom} T(!new)` | Parameters, returns, locals, fields of modeled structs/enums/tuples/optionals/arrays, arguments/returns of `//@ extern` functions | `==`/`!=`, `Set<T>`, `Dictionary<T, V>`, member/field/method access, `init(...)`, mutation |
| `equatable` | `type {:axiom} T(==, !new)` | Everything in `opaque`, plus `==`/`!=` and synthesized `Equatable` on containing structs/enums | `Set<T>`, `Dictionary<T, V>`, member/field/method access, `init(...)`, mutation |
| `hashable` | `type {:axiom} T(==, !new)` | Everything in `equatable`, plus `Set<T>`, `Dictionary<T, V>` keys, and synthesized `Hashable` on containing structs/enums | Member/field/method access, `init(...)`, mutation |

Explicit operations on an opaque type (for example, `SignalServiceAddress.init(_ serviceId: ServiceId)` or `Fingerprint.dataRepresentation() -> Data`) are **not** granted automatically; they must be declared separately via existing `//@ extern` function/property contracts (each producing its own `dafny audit` finding) or verified computed-property extensions on the opaque type.

### 3.3 Declaration Surface & Compiler Conformance Probe

LemmaSwift reuses the existing `//@ extern` directive family in Swift companion files (`sources`), keeping all trust boundaries in one uniform, compiler-checked syntax:

```swift
// In LemmaSwiftSupport/GroupMembershipExterns.swift (listed in `sources`):
import LibSignalClient

//@ extern opaque(hashable)
extension LibSignalClient.Aci {}

//@ extern opaque(hashable)
extension LibSignalClient.ServiceId {}

//@ extern opaque
extension LibSignalClient.IdentityKey {}
```

*(For a local unmodeled type declared in `compilationSources` or the same module, `//@ extern opaque(hashable)` can sit either directly on a non-generic `struct`/`enum`/`class` declaration or on an empty `extension LocalType {}` in an `Externs.swift` file — preserving strictly comments-only edits on existing production files. Empty extensions carrying `//@ extern opaque(...)` cannot have an `inheritanceClause`, `where` clause, or body members, and opaque declarations are rejected inside functions, protocols, and `#if` blocks.)*

**Compiler-verified capability check**:
Rather than trusting a string annotation, `opaqueProbeDeclarations` (`tools/src/Frontend/resolve.swift`) synthesizes a zero-runtime compile-time Swift probe for each declared opaque type:

```swift
// For `//@ extern opaque(equatable)` on T:
func __lemma_opaque_check_0(_ x: LibSignalClient.Aci) {
  func __reqEq<__E: Swift.Equatable>(_: __E) {}
  __reqEq(x)
}

// For `//@ extern opaque(hashable)` on T:
func __lemma_opaque_check_1(_ x: LibSignalClient.Aci) {
  func __reqHash<__H: Swift.Hashable>(_: __H) {}
  __reqHash(x)
}
```

If the Swift type does not actually conform to `Equatable` or `Hashable` in the compiler's type system, `swiftc -typecheck` rejects it immediately before any Dafny code is emitted. Built-in redeclarations and conflicting capabilities on the same type are also rejected (`tools/src/Frontend/types.swift`).

### 3.4 Fail-Closed Guardrails & Interaction with `stubModules`

1. **Refining `stubModules` Rule 1 (Explicit Allowlist Only)**:
   - Rule 1 ([DESIGN_STUB_MODULES.md](DESIGN_STUB_MODULES.md) §3.3) continues to reject *every* reference to any symbol, method, or type from a stubbed module — **with the sole narrow exception** of types explicitly registered as audited opaque types (plus any `//@ extern` functions explicitly declared in `sources` whose signatures mention those opaque types).
   - A stubbed type that is *not* explicitly declared `//@ extern opaque(...)` is still rejected fail-closed.
   - Any un-externed method, property, initializer, or operator (other than `==`/`!=` for `equatable`/`hashable`) on an opaque type from a stubbed module is still rejected fail-closed.

2. **Dafny Audit Visibility (`type {:axiom}`, Not Bare `type`)**:
   - Empirical check on Dafny 4.11.0 confirms:
     - `type OpaqueA(==)` → **0 `dafny audit` findings** (silent assumption!)
     - `type {:extern} OpaqueB(==)` → **0 `dafny audit` findings** (silent assumption!)
     - `type {:axiom} OpaqueC(==)` → **1 `dafny audit` finding**:
       `Warning: OpaqueC: Declaration has explicit {:axiom} attribute. Possible mitigation: Provide a proof or test.`
   - Therefore, every Tier B opaque type **must** emit `type {:axiom} <DafnyName>(!new)` (or `type {:axiom} <DafnyName>(==, !new)`), ensuring `dafny audit` reports 100% of opaque-type trust boundaries alongside `//@ extern` functions.
   - Empirically verified on Dafny 4.11.0: `type {:axiom} OpaqueId(==)` works directly inside `set<OpaqueId>`, `map<OpaqueId, V>`, modeled `datatype` fields, `Option<OpaqueId>`, and definite-assignment `method` locals/returns without requiring a `(0)` default-value or inhabitance assumption.

3. **Zero Structural Leakage**:
   - Even if an opaque type's Swift definition happens to be visible in `compilationSources` or a stub file (e.g., `public struct Aci { ... }` or `class SignalServiceAddress`), LemmaSwift never models its stored properties, never synthesizes memberwise initializers, and rejects any field read or `mutating` call on it.
   - The empty `extension T {}` carrying `//@ extern opaque(...)` must have an empty member block and no `where` clause (any `//@ extern` methods live in ordinary extensions with their own `//@ extern` directives).

4. **Manifest & Freshness**:
   - Because `//@ extern opaque(...)` lives in a `sources` file (and any stub module defining the type is already hashed in `proof-manifest.json`), modifying or removing an opaque declaration automatically invalidates `lemmaswift freshness`.

---

## 4. Soundness Scope & Honest Trust Assumptions

### What Dafny Proves (and Cannot Falsely Prove)

Modeling a type as an uninterpreted `type {:axiom} T(==)` means Dafny proves properties universally quantified over **all possible mathematical sets** `T` (including empty, singleton, and infinite domains). In particular, Dafny cannot prove `exists x, y: T :: x != y` or finite cardinality without an explicit precondition — preventing unsound size assumptions.

As a concrete preview, probing `GroupMembership.canLocalUserLeaveGroupWithoutChoosingNewAdmin` against `type {:axiom} OpaqueId(==)` immediately surfaces a real precondition boundary:

```dafny
type {:axiom} OpaqueId(==)
method CanLeave(local: OpaqueId, members: set<OpaqueId>, admins: set<OpaqueId>) returns (res: bool)
  requires local in members && admins <= members
  ensures res ==> (admins - {local} != {} || members - {local} == {}) // FAILS if admins == {}!
```

Dafny produces the exact counterexample `admins == {}` with `|members| >= 2`: when a group already has *no* admins, `Set([localAci]) != admins` is `true`, so the function returns `true` even though leaving leaves a non-empty admin-less group. Adding `requires admins != {}` verifies immediately.

### Explicit Runtime Assumptions (Audited via `dafny audit`)

Declaring `//@ extern opaque(...)` on a Swift type `T` places the following obligations on the human auditor (and `dafny audit` flags each such type):

1. **Value semantics / referential transparency** (all levels): Values of `T` exhibit no observable shared mutable state across verified calls. (For immutable reference types such as `SignalServiceAddress`, the auditor vouches that no mutating alias exists during verified execution.)
2. **Total equivalence-relation `==`** (`equatable`, `hashable`): Swift's `==` on `T` terminates without trapping, satisfies reflexivity, symmetry, and transitivity, and is congruent with every `//@ extern` `//@ pure` function taking `T` (since Dafny treats `a == b ==> f(a) == f(b)` as a logical axiom of equality).
3. **Consistent `Hashable`** (`hashable`): `a == b ==> hash(a) == hash(b)` and `hash(into:)` never traps or mutates observable state, justifying modeling Swift `Set<T>` / `Dictionary<T, V>` as Dafny `set<T>` / `map<T, V>`.

*(For Tier A `Foundation.UUID`, these three properties are guaranteed by Foundation's immutable 128-bit value implementation.)*

---

## 5. Implementation & Test Coverage

- **Implementation files**:
  - [tools/src/Core/ir.swift](../tools/src/Core/ir.swift): `.uuid` and `.opaque(id: String, capability: OpaqueCapability)` on `VerificationType`, plus `VerificationOpaqueType` metadata on modules.
  - [tools/src/Frontend/extract.swift](../tools/src/Frontend/extract.swift): recognize `//@ extern opaque`, `//@ extern opaque(equatable)`, and `//@ extern opaque(hashable)` on empty `extension` declarations (rejecting non-empty bodies, `inheritanceClause`, or generic constraints) and directly on non-generic `struct`/`enum`/`class` declarations (rejecting declarations inside functions, protocols, or `#if` blocks).
  - [tools/src/Frontend/resolve.swift](../tools/src/Frontend/resolve.swift): synthesize `Swift.Equatable` / `Swift.Hashable` compiler probes (`opaqueProbeDeclarations` using `__reqEq`/`__reqHash`); register opaque type USRs & canonical spellings; allow verified computed-property and `//@ extern` extensions on opaque types; enforce `stubModules` Rule 1 while permitting explicitly declared opaque types.
  - [tools/src/Frontend/types.swift](../tools/src/Frontend/types.swift) & [tools/src/Frontend/nominals.swift](../tools/src/Frontend/nominals.swift): map `Foundation.UUID` and registered opaque types; reject built-in redeclarations or conflicting capabilities; wire `supportsEquality` (`equatable`/`hashable`) and `supportsHashability` (`hashable`) into synthesized struct/enum conformance checks and `Set`/`Dictionary` type checks.
  - [tools/src/Core/dafny-support.swift](../tools/src/Core/dafny-support.swift) & [tools/src/Core/dafny.swift](../tools/src/Core/dafny.swift): emit on-demand `type SwiftUUID(==, !new)` in `__LemmaSwiftSupport.dfy` and `type {:axiom} <Name>(!new)` / `type {:axiom} <Name>(==, !new)` for user-declared opaque types via `DafnySupportNeeds`.
- **Test matrix** ([`tools/test-opaque-types.sh`](../tools/test-opaque-types.sh)):
  1. *Positive (`Foundation.UUID`)*: struct containing `UUID`, `==`/`!=`, `Set<UUID>`, `Dictionary<UUID, Int>` verifies with **0 `dafny audit` findings**.
  2. *Positive (`opaque`)*: external type stored in a modeled struct field and passed through verified functions verifies; `dafny audit` reports **exact count 1**.
  3. *Positive (`equatable` / `hashable`)*: stub-module type declared `//@ extern opaque(hashable)` used in `==`, `Set<T>`, `Dictionary<T, V>`, and modeled enum associated value verifies; `dafny audit` reports **exact count 1**.
  4. *Negative (capability violation — `==`)*: comparing an `opaque` (non-`equatable`) type with `==` is rejected fail-closed.
  5. *Negative (capability violation — `Set`/`Dictionary`)*: putting an `equatable` (non-`hashable`) type in `Set<T>` or as a `Dictionary<T, V>` key is rejected fail-closed.
  6. *Negative (compiler conformance probe)*: declaring `//@ extern opaque(hashable)` on a Swift type that does not conform to `Hashable` is rejected by `swiftc`.
  7. *Negative (member leakage)*: reading a stored property, calling a non-`//@ extern` method, or invoking an initializer on an opaque type is rejected fail-closed.
  8. *Negative (`stubModules` Rule 1 preserved)*: referencing an *undeclared* type from the same stub module is still rejected fail-closed.

---

## 6. Settled Design Decisions

1. **Declaration surface:** Uses Swift `//@ extern opaque(...)` annotations (on empty `extension T {}` or directly on non-generic `struct`/`enum`/`class`), not TOML `opaqueTypes`, so single-file `check` and workspace mode share one compiler-checked surface.
2. **Built-in `Foundation.UUID`:** Emitted on demand as zero-axiom `type SwiftUUID(==, !new)` in `__LemmaSwiftSupport.dfy` (`0` `dafny audit` findings).
3. **Reference-backed opaque types (`class`):** Accepted under `//@ extern opaque(...)`, covered by the `type {:axiom}` audit finding and §4's value-semantics assumption.
4. **Dafny type characteristics:** Emits `(!new)` / `(==, !new)` for both `SwiftUUID` and Tier B opaque types to declare heap-independence explicitly in Dafny.
