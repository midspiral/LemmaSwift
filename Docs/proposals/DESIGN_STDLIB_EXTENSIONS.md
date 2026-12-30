# [Proposal] Design: Verified Extensions on Standard-Library and External Modeled Types

> [!NOTE]
> ***Proposal* — Intentionally Not Yet Implemented:** This document is a forward-looking design proposal for a capability that is **not yet implemented** in `tools/` on purpose. It is staged here for design review before any implementation begins; see [SUBSET.md](../SUBSET.md) for what `lemmaswift` accepts today.

> **Status:** *Proposal* (intentionally not yet implemented — requires review before implementation)  
> **Motivating Case Studies:** `swift-asn1` (`extension Array where Element == UInt8`, `extension Int`, `extension UInt`, `extension FixedWidthInteger`, `extension ArraySlice where Element == UInt8`), `swift-http-types`, `swift-certificates`  
> **Related Docs:** [DESIGN_PROTOCOLS.md](DESIGN_PROTOCOLS.md), [DESIGN_SWIFT_GENERICS.md](../DESIGN_SWIFT_GENERICS.md), [DESIGN_OPAQUE_TYPES.md](../DESIGN_OPAQUE_TYPES.md), [DESIGN_VALUE_SEMANTICS.md](../DESIGN_VALUE_SEMANTICS.md), [SUBSET.md](../SUBSET.md)

---

## 1. Problem & Motivation

Idiomatic Swift libraries rely heavily on extending modeled standard-library and Foundation value types rather than writing free functions. For example, in Apple's `swift-asn1`:

```swift
// Constrained generic stdlib extension with mutating methods & associated typealias `Index`:
extension Array where Element == UInt8 {
    mutating func _moveRange(offset: Int, range: Range<Index>) { ... }
    mutating func writeUsing7BitBytesASN1Discipline(unsignedInteger identifier: UInt) { ... }
    mutating func writeIdentifier(_ identifier: ASN1Identifier, constructed: Bool) { ... }
}

// Concrete stdlib integer extension with computed property:
extension Int {
    var _bytesNeededToEncode: Int { ... }
}

// Protocol extension on a stdlib protocol:
extension FixedWidthInteger {
    internal var neededBytes: Int { ... }
}

// Concrete stdlib extension with initializer:
extension UInt {
    init<Bytes: Collection>(sevenBitBigEndianBytes bytes: Bytes) throws where Bytes.Element == UInt8 { ... }
}
```

Currently, LemmaSwift handles external extensions via a narrow special case in [`resolve.swift:519-541`](../../tools/src/Frontend/resolve.swift#L519-L541) (`externalExtensionOwnerType`) covering `Data`, `UUID`, `String`, and audited `//@ extern opaque(...)` types:

```swift
if spelling == "Data" || spelling == "Foundation.Data" { return ("#ext:Foundation.Data", .data) }
if spelling == "UUID" || spelling == "Foundation.UUID" { return ("#ext:Foundation.UUID", .uuid) }
if spelling == "String" || spelling == "Swift.String" { return ("#ext:Swift.String", .text) }
// plus SourceKit lookup into `nominals.opaqueTypesByID[sym.usr]`
```

Any verified method, computed property, or initializer inside `extension Int`, `extension UInt8`, `extension Array where Element == UInt8`, `extension [UInt8]`, `extension Array`, or `extension FixedWidthInteger` is rejected with:

```text
Extensions on unmodeled types, classes, or protocols are unsupported
```

Even for the currently supported external types, support is asymmetric (`#ext:Foundation.Data` is hardcoded in separate places across `resolve.swift`, `expressions.swift`, and `expressions-stdlib.swift` for initializers and `mutating` methods, while `String`, `UUID`, and opaque types follow narrower paths).

---

## 2. Architectural Gaps & Soundness Traps in the Current Implementation

Extending `externalExtensionOwnerType` ad-hoc with more `if spelling == ...` branches exposes six structural issues that must be solved systematically:

### 2.1 Surface Syntax Spelling vs. Canonical Compiler Identity
Matching `ext.extendedType.trimmedDescription` breaks under valid Swift equivalences:
- `extension Array where Element == UInt8`
- `extension Swift.Array where Element == Swift.UInt8`
- `extension [UInt8]` (Swift 5.7+ sugar `ArrayTypeSyntax`)
- `typealias Octets = [UInt8]; extension Octets`

If two extensions on the same underlying type receive different synthetic owner IDs (e.g., `"#ext:Swift.Array<UInt8>"` vs `"#ext:[UInt8]"`), unqualified self-calls to `mutating` methods (`statements.swift:1345`: `sig.ownerTypeID == selfParam.ownerTypeID`) and initializer lookup (`expressions-stdlib.swift:472`) will silently disagree.

### 2.2 Remaining Owner Hardcoding and External `where` Clauses
- `signature`, `propertySignature`, and `initializerSignature` now share unified owner resolution via `resolveCallableOwner` (`resolve.swift:362-405`), which only invokes `enclosingExtensionConstraints` when `ownerTypeID != nil` (project-defined nominals).
- However, `externalExtensionOwnerType` (`resolve.swift:519-541`) does not parse `ext.genericWhereClause` on stdlib containers (e.g., `extension Array where Element == UInt8`), so constrained stdlib extensions still need dedicated owner-constraint extraction.
- `initializerSignature` (`resolve.swift:612`), `lowerDataInitializerBody` (`resolve.swift:658`), `translateModuleCore` (`resolve.swift:223`), `expressions.swift:438`, and `expressions-stdlib.swift:472` still hardcode `Foundation.Data` (`"#ext:Foundation.Data"` / `.data`) instead of using the resolved `externalOwner.type`.

### 2.3 Incomplete Member-Access Dispatch for Stdlib Receivers
In `expressions.swift:578-645` (`translateMemberAccess`):
- `.int`, `.uint8`, `.fixedInt` (aside from `.bigEndian` on `UInt16`/`UInt32`/`UInt64` at lines 635–641), and `.bool` receivers fall through to `default: return nil` — they never invoke `verifiedComputedProperty`, so `x._bytesNeededToEncode` on `Int` fails even if the property itself is extracted.
- `.sequence`, `.arraySlice`, `.set`, and `.dictionary` route to `collectionMemberAccess`, which returns `nil` for non-`Swift` properties instead of falling back to `verifiedComputedProperty`.
- Builtin stdlib checks must strictly verify `binding.moduleName == "Swift"` (or check `signaturesByID[binding.usr]` first) so a user-defined extension property/method in the current module can never collide with or be shadowed by hardcoded stdlib rules.

### 2.4 Implicit Generic Parameters of Stdlib Containers
In `extension Array { func second() -> Element? }`, `Element` is **not** declared in `func`'s `genericParameterClause`; it is inherited from `Swift.Array<Element>`. Likewise for `Optional<Wrapped>`, `Set<Element>`, and `Dictionary<Key, Value>`.
- For a **constrained concrete** extension (`extension Array where Element == UInt8`), `Element` is fully substituted to `.uint8` (zero extra Dafny type parameters).
- For an **unconstrained** or **protocol-constrained** extension (`extension Array`, `extension Array where Element: Equatable`), `Element` must be injected into the function's `generics` (and `equatableGenerics` when constrained to `Equatable`/`Hashable`), and `self` has type `.sequence(.parameter("Element"))`.
- If the method also declares its own generic parameter with a colliding name or references associated typealiases like `Index` (`Range<Index>` in `extension Array where Element == UInt8`), surface syntax cannot resolve them — SourceKit's canonicalized parameter types must remain the single source of truth.

### 2.5 Specification Helper Synthesis (`resolve-specs.swift` & `extract.swift`)
LemmaSwift typechecks `//@ requires`, `//@ ensures`, `//@ invariant`, and `//@ decreases` by injecting synthesized helper functions into a shadow `extension <sourceOwner> <whereClause>` at the end of the source file (`extract.swift:358-407`, `resolve-specs.swift`).
- `extension [UInt8] { ... }` produces `sourceOwner == "[UInt8]"`; `extension [UInt8] { private func __lemma_... }` is valid Swift 5.7+, whereas `private extension [UInt8]` or nested `extension` combinations require care with access control (`private` vs `fileprivate` vs `@inlinable`).
- For `extension Array where Element == UInt8`, `sourceOwner` is `"Array"` and `sourceExtensionWhereClause` is `" where Element == UInt8"`, which already synthesizes valid `extension Array where Element == UInt8 { ... }` — but chained constraints (`where Element == UInt8, ...`) or qualified `Self.Element == UInt8` must be handled consistently between `extract.swift` and `resolve.swift`.

### 2.6 Protocol Extensions (`extension FixedWidthInteger`, `extension Collection`)
Protocol extensions are fundamentally different from concrete or container extensions:
- `Self` is an abstract protocol-constrained type parameter, not a concrete Dafny type.
- Properties like `Self.isSigned`, `self.bitWidth`, `self.leadingZeroBitCount`, and operators like `>` / `%` / `+` dispatch through protocol witness tables whose semantics vary by conforming type (e.g., `Int` vs `UInt` vs `UInt8` vs `Int32` in `FixedWidthInteger.neededBytes`).
- Verifying a protocol extension once generically requires either:
  1. **Bounded protocol modeling** (defining a Dafny trait/abstract contract per supported stdlib protocol — see [DESIGN_PROTOCOLS.md](DESIGN_PROTOCOLS.md)), or
  2. **Call-site monomorphization** (instantiating and verifying the extension body at each concrete modeled conforming type `T` at which it is called, e.g., `UInt.neededBytes`, `Int.neededBytes`).
- Conflating protocol extensions with concrete stdlib extensions would compromise soundness if a generic proof assumed `Int` bounds for an unsigned `Self` or vice versa.

---

## 3. Proposed Design

### 3.1 Canonical External Owner Representation

Replace ad-hoc string matching in `resolve.swift` with a compiler-backed resolver returning a structured `ExternalExtensionOwner`:

```swift
struct ExternalExtensionOwner {
  let id: String                        // Canonical owner ID derived from VerificationType
  let selfType: VerificationType        // Receiver type (may contain .parameter("Element"), etc.)
  let implicitGenerics: [String]        // e.g. ["Element"] for unconstrained `extension Array`
  let equatableGenerics: Set<String>    // e.g. ["Element"] for `extension Array where Element: Equatable`
  let allowsMutating: Bool              // Value-semantic mutability policy
  let allowsInitializers: Bool          // Whether `init` / `init?` lowering is supported
}
```

#### Canonical Owner ID Function
Define a deterministic canonical key from the base modeled type constructor (independent of surface spelling, module qualification, or `typealias`es):

```swift
func canonicalExternalOwnerID(for type: VerificationType) -> String
```

Examples:
| Swift extension header | Canonical `id` | `selfType` | `implicitGenerics` |
|---|---|---|---|
| `extension Int` / `extension Swift.Int` | `#ext:Swift.Int` | `.int` | `[]` |
| `extension UInt8` | `#ext:Swift.UInt8` | `.uint8` | `[]` |
| `extension UInt` | `#ext:Swift.UInt` | `.fixedInt(.uint)` | `[]` |
| `extension Bool` | `#ext:Swift.Bool` | `.bool` | `[]` |
| `extension String` | `#ext:Swift.String` | `.text` | `[]` |
| `extension Data` | `#ext:Foundation.Data` | `.data` | `[]` |
| `extension UUID` | `#ext:Foundation.UUID` | `.uuid` | `[]` |
| `extension Array where Element == UInt8` | `#ext:Swift.Array<UInt8>` | `.sequence(.uint8)` | `[]` |
| `extension [UInt8]` | `#ext:Swift.Array<UInt8>` | `.sequence(.uint8)` | `[]` |
| `extension Swift.Array where Element == Swift.UInt8` | `#ext:Swift.Array<UInt8>` | `.sequence(.uint8)` | `[]` |
| `extension Array` | `#ext:Swift.Array<*>` | `.sequence(.parameter("Element"))` | `["Element"]` |
| `extension Array where Element: Equatable` | `#ext:Swift.Array<*>` | `.sequence(.parameter("Element"))` | `["Element"]` |
| `extension Optional where Wrapped == Int` | `#ext:Swift.Optional<Int>` | `.optional(.int)` | `[]` |
| `extension Set where Element == String` | `#ext:Swift.Set<String>` | `.set(.text)` | `[]` |
| `extension Dictionary where Key == String, Value == Int` | `#ext:Swift.Dictionary<String,Int>` | `.dictionary(key: .text, value: .int)` | `[]` |

#### Compiler-Backed Type Resolution (No Fragile Syntax Matching)
Instead of matching raw `ext.extendedType.trimmedDescription`:
1. Resolve the extended type token via SourceKit (`session.symbol(at:)`), obtaining its canonical USR / module + metatype spelling (which automatically unwraps `typealias`es and distinguishes `Swift.Int` from a user-defined `struct Int`).
2. Recognize `[T]` (`ArrayTypeSyntax`), `T?` (`OptionalTypeSyntax`), and `[K: V]` (`DictionaryTypeSyntax`) by resolving their child types through `verificationType` (with SourceKit symbol lookup fallback for user-defined nominal elements like `extension [MyStruct]`).
3. For generic stdlib types (`Swift.Array`, `Swift.Optional`, `Swift.Set`, `Swift.Dictionary`), inspect `ext.genericWhereClause`:
   - `Element == ConcreteType` (or `Self.Element == ConcreteType`): resolve `ConcreteType` through `verificationType` + SourceKit symbol lookup; substitute into `selfType` and omit `Element` from `implicitGenerics`.
   - `Element: Equatable` / `Element: Hashable`: keep `Element` in `implicitGenerics` and add to `equatableGenerics`.
   - Any unsupported constraint (e.g., `Element: Comparable`, `Element: MyProtocol`, associated-type constraints beyond the container's own parameters): throw an explicit diagnostic (`"Unsupported constraint on standard-library extension: ..."`).

### 3.2 Mutability & Initializer Policy by External Owner

| Owner Type | Non-mutating methods & computed properties | `mutating` methods | `init` / `init?` |
|---|---|---|---|
| `Int`, `UInt8`, `UInt16`, `UInt32`, `UInt64`, `UInt`, `Int32`, `Int64`, `Bool` | Supported | Supported (`self` reassigned as value) | Supported (non-throwing / failable; throwing initializers tracked under [`EN-13`](../ISSUES.md#en-13-throwing-initializers-custom-subscripts-property-observers-and-higher-order-closures) / [DESIGN_INITIALIZERS.md](../DESIGN_INITIALIZERS.md)) |
| `Array<T>` (concrete or generic) | Supported | Supported (`self` updated as `seq<T>`, including `self.append`, `self[i] = ...`, calling sibling `mutating` methods) | Supported (via `self = ...`) |
| `Set<T>`, `Dictionary<K, V>` | Supported | Supported (subject to `validateHashableKeyType`) | Supported |
| `Optional<T>` | Supported | Supported | Supported |
| `Foundation.Data` | Supported | Supported (already implemented) | Supported (already implemented) |
| `Swift.String` | Supported | Phase 2+ (respecting `textProfile`) | Phase 2+ |
| `Foundation.UUID` | Supported | Rejected (opaque value representation) | Rejected unless `//@ extern` |
| `@opaque` types | Supported | Rejected (already enforced) | Rejected unless `//@ extern` |
| `ArraySlice<T>` | Deferred (see [DESIGN_SLICES_AND_INDICES.md](../DESIGN_SLICES_AND_INDICES.md) for `startIndex` fidelity) | Deferred ([DESIGN_SLICES_AND_INDICES.md](../DESIGN_SLICES_AND_INDICES.md)) | Deferred ([DESIGN_SLICES_AND_INDICES.md](../DESIGN_SLICES_AND_INDICES.md)) |

### 3.3 Unified Dispatch & Lowering Rules

1. **Remove `#ext:Foundation.Data` special cases**:
   - In `resolve.swift` (`translateModuleCore`, `resolveCallableOwner`, `initializerSignature`, `lowerDataInitializerBody`), derive `selfType` uniformly from `externalOwner.selfType` rather than checking `ownerTypeID == "#ext:Foundation.Data"` or `.data`.
   - Keep external `where` clauses owned by `externalExtensionOwner` inside `resolveCallableOwner`, while `enclosingExtensionConstraints` remains scoped to project-defined nominals (`ownerTypeID != nil`).
   - In `expressions.swift` (`failableInitCall` / `recordConstruction`) and `expressions-stdlib.swift`, generalize constructor dispatch from `#ext:Foundation.Data` to any external owner with `allowsInitializers == true` whose USR is registered in `signaturesByID`.
2. **Member-access dispatch (`expressions.swift:translateMemberAccess`)**:
   - Check `verifiedComputedProperty` as a fallback for `.int`, `.uint8`, `.fixedInt`, `.bool`, `.sequence`, `.set`, `.dictionary`, `.optional`, `.text`, and `.data` whenever the member is not a built-in stdlib property (`binding.moduleName != "Swift"` / not handled by builtin rules).
   - Never allow a user extension property with the same name as a stdlib property to be misclassified as a stdlib builtin (existing `binding.moduleName == "Swift"` guards already enforce this for `Array`; verify every receiver branch checks `binding.moduleName == "Swift"` or `"Foundation"`).
3. **Mutating method calls (`statements.swift:mutatingMethodStatement`)**:
   - Already supports any `mutablePath(base)` receiver (local `var`, `self`, struct field of type `[UInt8]`, etc.).
   - Verify that when a `mutating` method on `extension Array where Element == UInt8` calls another `mutating` method on `self` (either `self.foo(...)` or unqualified `foo(...)`), both share the exact canonical `ownerTypeID` (`#ext:Swift.Array<UInt8>`).
   - For generic `extension Array` mutating methods called on a concrete `var buf: [UInt8]`, pass the instantiated type arguments cleanly to Dafny's polymorphic method (`method Foo<Element>(...)`).
4. **Dafny naming & collision avoidance (`dafny.swift` / `DafnyNameAllocator`)**:
   - Prefix or qualify Dafny symbols generated for external extensions cleanly (already handled by `DafnyNameAllocator` using unique USRs, disambiguating e.g. `Int_bytesNeededToEncode` vs `UInt_bytesNeededToEncode`).
   - Emit explicit `requires` / `ensures` on `\old(self)` for `mutating` external extension methods using the exact same `in/out` parameter convention already proven for `struct` and `Foundation.Data` mutating methods.

### 3.4 Protocol Extensions (Phase 4 — Separate Review Gate)

For protocol extensions such as `extension FixedWidthInteger { var neededBytes: Int }`:
- **Do not** handle via `externalExtensionOwner`.
- Coordinate with [DESIGN_PROTOCOLS.md](DESIGN_PROTOCOLS.md) using **monomorphized specialization** as the first safe strategy:
  1. When a verified function calls `UInt(self).neededBytes`, SourceKit resolves the callee USR to `FixedWidthInteger.neededBytes` with concrete substitution `Self := Swift.UInt`.
  2. If `FixedWidthInteger.neededBytes` is annotated `//@ verify`, LemmaSwift clones/specializes its AST with `Self := .fixedInt(.uint)` (evaluating compile-time static protocol witnesses like `Self.isSigned == false`, `Self.bitWidth == 64` as constants) and verifies the specialized Dafny function `UInt_neededBytes`.
  3. Each distinct concrete `Self` type used across the module (`UInt`, `Int`, `Int32`, `UInt8`, etc.) gets its own verified specialization; uninstantiated protocol extensions are either rejected or require an explicit specialization list (e.g., `//@ specialize(UInt, Int)`).
- This guarantees **100% soundness** across signed vs. unsigned widths without needing full higher-order trait axiomatization in Dafny.

---

## 4. Phased Implementation Plan

### Phase 1 — Concrete Modeled Stdlib Value Extensions
- Replace the narrow spelling match in `externalExtensionOwnerType` (`resolve.swift:519-541`) with SourceKit-backed canonical resolution for all concrete modeled stdlib/Foundation value types (`Int`, `UInt8`, `UInt16`, `UInt32`, `UInt64`, `UInt`, `Int32`, `Int64`, `Bool`, `String`, `Data`, `UUID`) alongside existing audited opaque types.
- Wire `verifiedComputedProperty` fallback in `expressions.swift:translateMemberAccess` for `.int`, `.uint8`, `.fixedInt`, `.bool`, `.sequence`, `.set`, `.dictionary`, `.optional`.
- Remove `#ext:Foundation.Data` hardcoding in `resolve.swift`, `expressions.swift`, and `expressions-stdlib.swift`.
- **Files touched:** `resolve.swift`, `expressions.swift`, `expressions-stdlib.swift`.
- **Immediate payoff:** Verifies `extension Int`, `extension UInt8`, `extension UInt`, `extension Bool` helpers and computed properties (e.g., `Int._bytesNeededToEncode` once `neededBytes` is available).

### Phase 2 — Constrained Concrete Generic Stdlib Extensions
- Support `extension Array where Element == T`, `extension [T]`, `extension Optional where Wrapped == T`, `extension Set where Element == T`, `extension Dictionary where Key == K, Value == V` (with `T`/`K`/`V` any concrete modeled type, including project `struct`/`enum` types).
- Ensure `resolveCallableOwner` delegates external `where` clauses to `externalExtensionOwner` consistently across methods, computed properties, and initializers.
- Canonicalize owner IDs across `Array where Element == UInt8`, `Swift.Array where Element == Swift.UInt8`, `[UInt8]`, and `typealias`es.
- Verify `mutating` self-calls (`writeIdentifier` calling `self.writeUsing7BitBytesASN1Discipline`) and associated typealiases (`Range<Index>` -> `Range<Int>`).
- **Files touched:** `resolve.swift`, `extract.swift`, `expressions.swift`, `statements.swift`.
- **Immediate payoff:** Unlocks `Array._moveRange(offset:range:)`, `Array.writeUsing7BitBytesASN1Discipline(unsignedInteger:)`, and `Array.writeIdentifier(_:constructed:)` in `swift-asn1` (alongside fixed-width integer stdlib builtins `bitWidth` and `leadingZeroBitCount`; `T(truncatingIfNeeded:)` is already shipped).

### Phase 3 — Unconstrained & `Equatable`-Constrained Generic Stdlib Extensions
- Support `extension Array`, `extension Array where Element: Equatable`, `extension Optional`, `extension Set`, `extension Dictionary` by injecting the container's implicit generic parameters (`Element`, `Wrapped`, `Key`, `Value`) into `FunctionSignature.generics` / `equatableGenerics`.
- Handle generic method instantiation at call sites (both non-mutating and mutating) and verify `SpecificationSource` helper synthesis with container generics.
- **Files touched:** `resolve.swift`, `resolve-specs.swift`, `expressions.swift`, `statements.swift`, `dafny.swift`.

### Phase 4 — Monomorphized Stdlib Protocol Extensions
- Coordinate with [DESIGN_PROTOCOLS.md](DESIGN_PROTOCOLS.md) to support `extension FixedWidthInteger` and `extension Collection where Element == UInt8` via call-site monomorphization (evaluating `Self.isSigned`, `Self.bitWidth`, etc. per concrete type).
- **Immediate payoff:** Unlocks `FixedWidthInteger.neededBytes` and `Int._bytesNeededToEncode` end-to-end in `swift-asn1`.

---

## 5. Testing Strategy

### Positive Tests
- **Phase 1**:
  - `extension Int` with verified `//@ pure` computed property and method, called from another verified function and from `//@ ensures`.
  - `extension UInt8` with `mutating func` modifying `self` (`self |= mask`), verifying `\old(self)` postcondition.
  - `extension UInt` with verified `init` / `init?` called from a verified function.
  - User-defined `struct Int` in a test fixture shadowing `Swift.Int` — SourceKit symbol resolution must distinguish the two without confusion.
- **Phase 2**:
  - `extension Array where Element == UInt8` with:
    - a `mutating func` taking `Range<Index>` (associated typealias),
    - a `mutating func` calling another `mutating func` on `self` (both `self.helper(...)` and unqualified `helper(...)`),
    - a computed property inside the constrained extension (verifying `resolveCallableOwner` handles external `where` clauses for properties as well as methods),
    - calling a method declared in `extension [UInt8]` from inside `extension Array where Element == Swift.UInt8` (canonical owner ID equivalence).
  - `extension Array where Element == MyStruct` (project-defined nominal element type).
  - `extension Optional where Wrapped == Int` with a verified pure helper method.
- **Phase 3**:
  - `extension Array` generic pure method (`func secondElement() -> Element?`) called at both `[Int]` and `[UInt8]`.
  - `extension Array where Element: Equatable` using `==` on `Element`, called on an `Equatable` element type.

### Negative Tests (Must Fail Translation or Verification)
- **Unsupported extension targets**:
  - `extension Array where Element: Comparable` (unsupported constraint) -> rejected with explicit constraint diagnostic.
  - `extension AnyObject` / `extension NSObject` / unmodeled class or protocol -> rejected.
  - `extension ArraySlice where Element == UInt8` (until `ArraySlice` extensions are explicitly designed atop [DESIGN_SLICES_AND_INDICES.md](../DESIGN_SLICES_AND_INDICES.md)) -> rejected cleanly rather than unsoundly assuming `startIndex == 0`.
- **Mutability & purity soundness**:
  - `mutating func` on `extension UUID` or `extension OpaqueType` -> rejected.
  - `mutating func` annotated `//@ pure` on `extension Array where Element == UInt8` -> rejected.
  - Calling a non-pure `extension Int` computed property inside `//@ ensures` -> rejected (`"Only verified pure properties are callable in specifications"`).
- **Generic bounds soundness**:
  - Calling an `extension Array where Element: Equatable` method on an array of a non-equatable opaque type -> rejected by `checkGenericEquatableBounds`.
- **Verification failure checks**:
  - False postcondition on a `mutating func` in `extension Array where Element == UInt8` (e.g., wrong `\old(self).count` relation) -> Dafny rejects with counterexample.
  - Out-of-bounds write in a `mutating func` on `extension Array where Element == UInt8` -> Dafny rejects index assertion.
