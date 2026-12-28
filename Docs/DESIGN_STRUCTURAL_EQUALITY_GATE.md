# Design: Compiler-Backed Structural `Equatable` / `Hashable` Synthesis Gate (`SI-01` & `SI-03`)

> **Status:** Implemented (branch `fix/si01-structural-equality-gate`)  
> **Tracks:** [`ISSUES.md` SI-01](ISSUES.md#si-01-remaining-structural-equatablehashable-synthesis-gate-edge-cases) (High), [`ISSUES.md` SI-03](ISSUES.md#si-03-generic-t-equatable--t-hashable-constraint-conflation-and-spelling) (Medium)  
> **Primary files:** [`tools/src/Frontend/nominals.swift`](../tools/src/Frontend/nominals.swift), [`tools/src/Compiler/sourcekit.swift`](../tools/src/Compiler/sourcekit.swift), [`tools/src/Frontend/types.swift`](../tools/src/Frontend/types.swift), [`tools/src/Frontend/expressions.swift`](../tools/src/Frontend/expressions.swift), [`tools/src/Frontend/resolve.swift`](../tools/src/Frontend/resolve.swift)  
> **Tests:** [`tools/test-soundness.sh`](../tools/test-soundness.sh), [`tools/test-nominals.sh`](../tools/test-nominals.sh)

---

## 1. Problem Statement

LemmaSwift models Swift `struct` and `enum` values as Dafny `datatype`s and lowers structural equality (`==` / `!=`) and `Set`/`Dictionary` key identity (`Hashable`) directly to Dafny's structural `datatype` equality. That translation is sound **if and only if** the Swift compiler actually dispatches `Equatable.==` and `Hashable.hash(into:)` / `hashValue` for a nominal type `T` to:

1. **Compiler-synthesized structural equality and hashing** (`__derived_struct_equals` / `__derived_enum_equals` and synthesized `hash(into:)` + synthesized `hashValue`), **or**
2. **Swift standard-library `RawRepresentable` equality and hashing** (`Swift.==(RawRepresentable, RawRepresentable)` and `Swift.RawRepresentable.hash(into:)` / `hashValue`) on a raw-value `enum` or single-stored-`rawValue` `struct`,

and recursively every stored field / enum payload type (or `RawValue`) also satisfies structural equality / hashability.

### Why the current gate in `nominals.swift` is insufficient (`SI-01`)

Today, [`NominalCatalog`](../tools/src/Frontend/nominals.swift) and [`nominalShape`](../tools/src/Frontend/nominals.swift) infer synthesis by syntactically inspecting the nominal declaration and its local extensions, paired with a direct call-site check in [`expressions.swift`](../tools/src/Frontend/expressions.swift) (`opBinding.moduleName == "Swift" || opBinding.isSynthesized`). Three concrete bypasses remain:

1. **`typealias` extensions are silently dropped (`nominals.swift:129-139, 193`):**
   `typeIdentity(_:session:)` rejects `.typealias` symbols, and `NominalCatalog.init` wraps it in `guard let target = try? typeIdentity(...) else { continue }`. Any extension written through a typealias (`typealias AC = AliasCustom; extension AC { static func == ...; func hash(into:) ...; var hashValue ... }` or `extension AC: CustomProto {}`) is completely invisible to `NominalBoundaryVisitor`, conformance checks, and member checks.
2. **Protocol extensions on allowlisted protocols — local or in imported `.swiftmodule`s (`nominals.swift:543-550`):**
   `nominalShape` allowlists 15 `Swift` protocols (`Equatable`, `Hashable`, `Comparable`, `Identifiable`, `CustomStringConvertible`, `Codable`, `Sendable`, etc.) under the assumption that conforming to them cannot supply a custom `==` or `hash(into:)` witness. In Swift, however:
   ```swift
   struct User: Hashable, Identifiable { let id: Int; let name: String }
   extension Equatable where Self: Identifiable {
     static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
   }
   extension Hashable where Self: Identifiable {
     func hash(into hasher: inout Hasher) { hasher.combine(id) }
   }
   ```
   - `swiftc` selects the protocol-extension witness **instead of synthesizing structural `==`/`hash(into:)`** — whether the protocol extension lives in the current module or in an imported `.swiftmodule` dependency.
   - **Empirical SourceKit limitation (verified on Apple Swift 6.4):** at a direct call site `a == b` on `User` (or on `enum BadRaw: Int, Identifiable`), SourceKit `cursorinfo` on `==` reports `usr = s:SQ2eeoiySbx_xtFZ` (`Swift.Equatable.==`, `moduleName = "Swift"`, `isSynthesized = false`). Thus the existing `opBinding.moduleName == "Swift"` check in `expressions.swift` **passes**, even though runtime executes the custom protocol-extension `==`!
   - The same override happens with `extension Equatable where Self == MyStruct`, `extension Hashable { ... }`, or `enum BadRaw: Int, Identifiable`.
3. **`#if`-wrapped extensions and conditional conformances (`nominals.swift:157-215`):**
   Although `NominalCatalog.topLevelDeclarations` now flattens top-level `IfConfigDeclSyntax`, any active `#if`-wrapped extension via a `typealias` is dropped by `try? typeIdentity(...)`, and `NominalBoundaryVisitor` relies on syntactic heuristics for `#if` blocks inside nominal bodies.

### Related generic constraint gap (`SI-03`)

In [`nominals.swift:72-127`](../tools/src/Frontend/nominals.swift#L72-L127), `equatableGenericParameters`, `whereClauseSupportsOnlyEquatable`, and `isSupportedExtensionWhereClause`:
1. Recognize `"Equatable"` / `"Hashable"` by raw syntax spelling rather than verifying `symbol.moduleName == "Swift"`, so a local `protocol Equatable {}` can spoof a generic constraint.
2. Conflate `T: Equatable` and `T: Hashable` into a single `equatableGenerics: Set<String>`, allowing `T: Hashable` (e.g., `Set<T>`) to be checked with `supportsEquality` instead of `supportsHashability` (unsound when instantiated with an `opaque(equatable)` type that is not `Hashable`).

---

## 2. Empirical Compiler Evidence (Apple Swift 6.4)

We probed the real Swift 6.4 toolchain (`sourcekitdInProc` + `swiftc -emit-silgen -whole-module-optimization -o -`) across 11 representative types, including an imported `.swiftmodule` (`Dep`) overriding `Equatable`/`Hashable`:

| Type | `swiftc -emit-silgen` `Equatable.==` witness thunk target | `swiftc -emit-silgen` `Hashable.hash(into:)` witness thunk target | SourceKit `cursorinfo` on `a == b` | SourceKit `cursorinfo` on `a.hash(into: &h)` |
| --- | --- | --- | --- | --- |
| `struct Good: Hashable` | `...GoodV23__derived_struct_equals...` | `...GoodV4hash4into...` | `Swift.Equatable.==` | `Good.hash(into:)` (`synth=true`) |
| `enum SimpleEnum` | `...SimpleEnumO21__derived_enum_equals...` | `...SimpleEnumO4hash4into...` | `Swift.Equatable.==` | `SimpleEnum.hash(into:)` (`synth=true`) |
| `enum PayloadEnum: Hashable` | `...PayloadEnumO21__derived_enum_equals...` | `...PayloadEnumO4hash4into...` | `Swift.Equatable.==` | `PayloadEnum.hash(into:)` (`synth=true`) |
| `enum RawEnum: Int` | `$ss2eeoiySbx_xtSYRzSQ8RawValueRpzlF` (stdlib) | `$sSYsSHRzSH8RawValueSYRpzrlE4hash4intoys6HasherVz_tF` (stdlib) | `Swift.Equatable.==` | stdlib `RawRepresentable.hash(into:)` |
| `struct RawStruct: RawRepresentable, Hashable` | `$ss2eeoiySbx_xtSYRzSQ8RawValueRpzlF` (stdlib) | `$sSYsSHRzSH8RawValueSYRpzrlE4hash4intoys6HasherVz_tF` (stdlib) | `Swift.Equatable.==` | stdlib `RawRepresentable.hash(into:)` |
| `CondGood<T>` (`extension ... where T: Hashable`) | `...CondGoodV...23__derived_struct_equals...` | `...CondGoodV...4hash4into...` | `Swift.Equatable.==` | `CondGood.hash(into:)` (`synth=true`) |
| `AliasCustom` (`extension AC { static func ==; func hash }`) | `...AliasCustomV2eeoiy...` *(not `__derived_*`)* | `...AliasCustomV4hash4into...` | `AliasCustom.==` (`synth=false`) | `AliasCustom.hash(into:)` (`synth=false`) |
| `LocalProtoOverride` (`extension Equatable/Hashable where Self: Identifiable`) | `$sSQ3Apps12IdentifiableRzrlE2eeoiy...` *(non-synth)* | `$sSH3Apps12IdentifiableRzrlE4hash4into...` *(non-synth)* | **`Swift.Equatable.==` (indistinguishable!)** | `App` ext `hash(into:)` (`synth=false`) |
| `ImportedProtoOverride` (`Dep.swiftmodule` ext) | `$sSQ3DepAA0A6MarkerRzrlE2eeoiy...` *(non-synth)* | `$sSH3DepAA0A6MarkerRzrlE4hash4into...` *(non-synth)* | **`Swift.Equatable.==` (indistinguishable!)** | `Dep` ext `hash(into:)` (`synth=false`) |
| `BadRaw: Int, Identifiable` (local proto ext) | `$sSQ3Apps12IdentifiableRzrlE2eeoiy...` *(non-synth)* | `...BadRawO4hash4into...` | **`Swift.Equatable.==` (indistinguishable!)** | `BadRaw.hash(into:)` |
| `DeprecatedHashVal` (`var hashValue: Int { a }`) | `...23__derived_struct_equals...` | `...4hash4into...` *(calls `hashValue` getter)* | `Swift.Equatable.==` | `hash(into:)` is `synth=true`, **`hashValue` is `synth=false`** |

Key takeaways from this table:
1. **`sil_witness_table` + witness thunk (`...TW`) in `swiftc -emit-silgen` is the exact runtime ground truth** for protocol witness dispatch — including `RawRepresentable` overrides (`BadRaw`), imported `.swiftmodule` protocol extensions (`ImportedProtoOverride`), `#if`-wrapped extensions, `typealias` extensions, and conditional conformances.
2. **One subtlety requires pairing SILGen with SourceKit `indexsource` / `isSynthesized`:** when the witness thunk calls a member on `T` itself (specifically `T.hash(into:)`, `T.hashValue.getter`, or a decoy handwritten `T.__derived_struct_equals`), SILGen's symbol name matches the synthesized name — whereas SourceKit `indexsource` / `isSynthesized` cleanly distinguishes a compiler-synthesized implicit member (`synth=true`, no source declaration) from any handwritten `func hash(into:)`, `var hashValue`, or decoy `static func __derived_*` (`synth=false`, explicit source declaration)!
3. On a real multi-file brownfield module (`swift-certificates`'s `X509ChainVerification`, using `stubModules` + `compilationSources`), `swiftc -emit-silgen -whole-module-optimization -o -` completed in **< 1 second** with exit code 0.

---

## 3. Alternatives Considered

| Approach | Closes `typealias` ext? | Closes `#if` ext? | Closes local & imported proto ext? | Closes `BadRaw` (`RawRepresentable` + proto ext)? | Cost / Complexity |
| --- | :---: | :---: | :---: | :---: | --- |
| **A. Syntactic-only patching** (expand `NominalCatalog` + scan local protocol extensions) | Partial | Partial | **No** (cannot see imported `.swiftmodule` extensions) | **No** | Low, but fundamentally unsound on imported deps |
| **B. SourceKit synthesized probes only** (`T.__derived_struct_equals` + `a.hash(into:)` + `a.hashValue`) | Yes | Yes | Mostly (`hash` yes; non-raw `==` yes via `__derived_*`) | **No** (`RawEnum` has no `__derived_enum_equals` and `a == b` reports `Swift.Equatable.==`) | Medium; leaves `BadRaw` open |
| **C. Two-layer compiler-backed gate (Proposed):** fix `NominalCatalog` `typealias` resolution + lazy `swiftc -emit-silgen` witness-table oracle paired with SourceKit declaration synthesis check | **Yes** | **Yes** | **Yes (100%)** | **Yes (100%)** | Clean, lazy (0 ms when unused), fail-closed |

---

## 4. Proposed Architecture (Option C)

### Layer 1: Complete `NominalCatalog` Extension Resolution (`nominals.swift`)

Even outside equality/hashability, `NominalCatalog` must never silently drop an active extension on a local nominal type:

1. **Resolve `ExtensionDeclSyntax.extendedType` semantically via `indexsource` + `cursorinfo`:**
   - Replace the `guard let target = try? typeIdentity(...) else { continue }` silent skip in `NominalCatalog.init` with a helper `extensionTargetIdentity(_ ext: ExtensionDeclSyntax, session: CompilerSession) -> String?`:
     1. First check `typeIdentity(ext.extendedType, session: session)` (handles direct `.struct`/`.enum`/`.class`/`.actor`/`.protocol` references).
     2. If the reference is a `.typealias` (or compound/nested alias), look up the matching `source.lang.swift.decl.extension.*` declaration in `session.report.declarations` on the extension's line and match its canonical target USR prefix (`s:e:<targetUSR>...`) against `types.keys` and `unsupportedOwners.keys`; for empty extensions with no `indexsource` `decl.extension.*` entry, fall back to `cursorinfo`'s `typeUSR` (`$s<mangled>mD` → `s:<mangled>`).
     3. Only skip when the extension is inside an **inactive `#if` branch** (no SourceKit binding at the token offset) or extends an external unmodeled type.
2. **Result:** Every active extension of a local nominal — direct, `#if`-wrapped, chained/nested `typealias`, or generic `typealias` — is attached to `catalog.extensions[target]`, walked by `NominalBoundaryVisitor`, and inspected for members and conformances.

### Layer 2: Lazy Compiler Witness-Table Oracle (`SwiftCompiler.emitWitnessTableEvidence`)

When a module actually checks `supportsEquality` or `supportsHashability` on any modeled local nominal type, invoke `swiftc -emit-silgen` **once per module** (cached lazily on `NominalModels`):
- **Immutable original sources:** Because `translateModuleCore` overwrites the temporary `paths` with specification helpers before constructing `NominalModels`, the lazy `witnessLoader` writes the immutable in-memory original `inputs` into an isolated ephemeral `__LemmaSwiftSILGen` subdirectory and runs `swiftc -emit-silgen -whole-module-optimization -o <silPath>` on those unmodified originals using the exact same `SwiftCompiler.arguments(...)`.
- **Complete compilation-source declaration coverage:** `NominalCatalog` collects `explicitWitnessDeclarations` from `session.report.declarations` across **every** `CompilerSession` in the module (i.e. all `compilationSources`, not just selected `sources`).

#### 4.1 What the SILGen parser extracts

For each `sil_witness_table` belonging to the current module whose protocol is `Equatable`, `Hashable`, or `RawRepresentable`:
1. Locate the witness thunk symbol (`...TW`) for:
   - `#Equatable."=="`
   - `#Hashable.hash` (`hash(into:)`)
   - `#Hashable.hashValue!getter`
   - `#Hashable._rawHashValue` (`_rawHashValue(seed:)`)
   - `#RawRepresentable.rawValue!getter`
2. Inspect each `sil ... @<thunk> ... { ... }` function body and record the **target callee symbol** referenced by its `function_ref @<callee>`.
3. For every resolved witness callee (`__derived_struct_equals`, `__derived_enum_equals`, `hash(into:)`, and `rawValue.getter`), collect every `function_ref @$...` appearing inside that callee's SIL body.
4. Index the extracted records by the nominal type's USR / mangled nominal prefix (`s:<mangledNominal>` matching the witness table's mangled type prefix).

#### 4.2 Exact acceptance predicates (Fail-Closed)

A modeled local nominal `T` (with USR `s:<M>`, e.g. `s:3App4GoodV`) passes the **structural `Equatable` witness check** iff **all** of the following hold:
1. SILGen contains a `sil_witness_table` for `T: Equatable` whose `#Equatable."=="` thunk dispatches to **one of**:
   - **Compiler-synthesized struct/enum equality:** target symbol matches exact member-prefix `$s<M>23__derived_struct_equalsySb...` (for `struct`) or `$s<M>21__derived_enum_equalsySb...` (for `enum`), or a same-module conditional extension `$s<M>AA<genericSig>lE23__derived_struct_equalsySb...` (anchored strictly before the parameter list, never substring matching), **AND** `explicitWitnessDeclarations[T]` contains **no** explicit source declaration named `==(_:_:)`, `__derived_struct_equals(_:_:)`, or `__derived_enum_equals(_:_:)` (defeating handwritten decoys), **AND** every `function_ref @$...` inside the synthesized `__derived_*_equals` body is an allowed comparison primitive (exact vetted Swift stdlib / `Foundation.UUID` ABI symbol in `vettedStdlibEqualsRefs`, an exact validated `equalsCallee` matching another known local nominal's `__derived_*_equals` member prefix, or a registered `opaque(equatable)` static `2eeoiy...tFZ` witness — defeating field-level free `==(FieldType, FieldType)` overload hijacks, argument-type name spoofing such as `enum __derived_struct_equals`, and module-name spoofing such as an `Array` extension in a module named `hashValue`).
   - **Swift stdlib `RawRepresentable.==`:** target symbol is exact stdlib `$ss2eeoiySbx_xtSYRzSQ8RawValueRpzlF`, **AND** `T` is either a raw-value `enum` or a `struct` with `fields.count == 1 && fields[0].name == "rawValue"` (stored property, not computed), **AND** `T` passes the **`RawRepresentable.rawValue` getter check**:
     - `#RawRepresentable.rawValue!getter` thunk dispatches to `T`'s own `rawValue` getter (not a protocol extension);
     - for a raw-value `enum`, `explicitWitnessDeclarations[T]` contains **no** explicit `rawValue` or `getter:rawValue` (proving `rawValue` is compiler-synthesized, not a custom/stateful `var rawValue`);
     - for a `RawRepresentable` `struct`, `explicitWitnessDeclarations[T]` contains **no** explicit `getter:rawValue` and the SIL body of `rawValue.getter` contains **zero** `function_ref` calls (pure stored-field projection).
2. Recursively, every substituted stored field / enum payload type (or `RawValue`) satisfies `supportsEquality`.

A modeled local nominal `T` passes the **structural `Hashable` witness check** iff **all** of the following hold:
1. `T` passes the structural `Equatable` witness check above.
2. `explicitWitnessDeclarations[T]` contains **no** explicit `hash(into:)`, `hashValue`, `getter:hashValue`, or `_rawHashValue(seed:)`.
3. SILGen contains a `sil_witness_table` for `T: Hashable` whose:
   - `#Hashable.hash` (`hash(into:)`) thunk dispatches to **one of**:
     - `T`'s own synthesized `hash(into:)` (whose SIL body contains only exact vetted Swift stdlib symbols in `vettedStdlibHashRefs`, i.e. `Hasher.combine` and builtin literal constructors), or
     - exact Swift stdlib `RawRepresentable.hash(into:)` (`$sSYsSHRzSH8RawValueSYRpzrlE4hash4intoys6HasherVz_tF`) passing the `rawValue` getter check above.
   - `#Hashable.hashValue!getter` thunk dispatches to `T`'s own synthesized `hashValue` getter (including word-substituted manglings such as `struct HashValue` → `04hashC0Sivg`), stdlib `Hashable.hashValue` (`$sSHsE9hashValueSivg`), or stdlib `RawRepresentable.hashValue` (`$sSYsSHRzSH8RawValueSYRpzrlE04hashB0Sivg`).
   - `#Hashable._rawHashValue` thunk dispatches **strictly** to exact Swift stdlib `Hashable._rawHashValue(seed:)` (`$sSHsE13_rawHashValue4seedS2i_tF`) or (for `RawRepresentable`) exact Swift stdlib `RawRepresentable._rawHashValue(seed:)` (`$sSYsSHRzSH8RawValueSYRpzrlE08_rawHashB04seedS2i_tF` / `$sSYsSHRzSH8RawValueSYRpzrlE13_rawHashValue4seedS2i_tF`) — blocking direct, `typealias`, `#if`, and local/imported protocol-extension overrides of `_rawHashValue(seed:)`.
4. Recursively, every substituted stored field / enum payload type (or `RawValue`) satisfies `supportsHashability`.

#### 4.3 Direct call-site checks & protocol allowlist retained as defense-in-depth

- [`expressions.swift`](../tools/src/Frontend/expressions.swift)'s existing direct call-site check (`opBinding.moduleName == "Swift" || opBinding.isSynthesized`) stays in place against free top-level `func ==` / `func !=` overloads and specialized `extension Box where T == Int { static func == ... }` overrides.
- `nominalShape`'s existing 15-protocol allowlist is retained as defense-in-depth (preserving existing `struct-tests.swift` expectations) while Layer 2 prevents even allowlisted protocols from smuggling nonstructural witnesses.

### Layer 3: Exact Generic Constraint Resolution (`SI-03`)

In [`nominals.swift`](../tools/src/Frontend/nominals.swift), [`extract.swift`](../tools/src/Frontend/extract.swift), and [`types.swift`](../tools/src/Frontend/types.swift):
1. Split `equatableGenerics: Set<String>` into `equatableGenerics: Set<String>` and `hashableGenerics: Set<String>` (with `Hashable` implying `Equatable`).
2. Resolve each generic constraint's protocol type token via `CompilerSession.symbol(at:)` and require `symbol.moduleName == "Swift"` and `symbol.usr == "s:SQ"` (`Swift.Equatable`) or `symbol.usr == "s:SH"` (`Swift.Hashable`) — rejecting spoofed local `protocol Equatable {}` / `protocol Hashable {}`.
3. In `checkGenericEquatableBounds` and `NominalModels.reference`, check `equatableGenerics` with `supportsEquality` and `hashableGenerics` with `supportsHashability` (rejecting both `opaque(equatable)` types and `Foundation.Data` passed to `T: Hashable` parameters — direct `Set<Data>` / `Dictionary<Data, V>` normalize `startIndex == 0`, whereas generic `T: Hashable` equality compares `SwiftData` records structurally including `startIndex`).

---

## 5. Edge Cases & Risk Mitigation

1. **SILGen on brownfield modules with `stubModules` / `compilationSources`:**
   - Risk: Could `swiftc -emit-silgen -whole-module-optimization` fail on an unverified sibling function in a brownfield repo where `swiftc -typecheck` succeeded (e.g., strict concurrency warnings promoted to errors, missing `@objc` runtime hooks, or incomplete stub bodies)?
   - Mitigation: Before shipping, run the SILGen witness-table extractor across **all** existing case studies (`swift-certificates`, `swift-asn1`, `swift-http-types`, `duckduckgo-apple-browsers`, `Signal-iOS`, `case-study`, `decido`, `talktimer`, `lemmaswift-showcase`). Also pass `-suppress-warnings` only if needed, and verify that SILGen runs on the exact original unmodified copies (before specification helpers are appended).
   - If SILGen ever fails unexpectedly, **fail closed** with a clear diagnostic rather than falling back to syntactic guessing.
2. **Swift toolchain mangling stability across Swift 6.x releases:**
   - Swift's ABI mangling for `Swift.Equatable.==`, `Swift.RawRepresentable.==`, `Swift.RawRepresentable.hash(into:)`, `__derived_struct_equals`, and `__derived_enum_equals` is ABI-stable on Apple platforms.
   - Even so, add an explicit self-check in our test suite (`test-soundness.sh`) asserting that a clean synthesized `struct`, `enum`, `RawEnum`, and `CondGood<T>` all pass, so any future toolchain mangling shift fails loudly in CI (fail-closed, never silently accepting a custom witness).
3. **Performance:**
   - Because SILGen is invoked lazily **only** when a module queries `supportsEquality` / `supportsHashability` on at least one local nominal type (and cached once per module), modules that only use primitive/stdlib types incur **0 ms** overhead, and modules that do compare/hash local nominals pay a single ~0.2–0.8 s `swiftc -emit-silgen` pass (negligible compared to Dafny verification).
4. **Multiple files in a module / `#if` compilation flags:**
   - Because `-emit-silgen` receives the exact `sourcePaths` and `compilerArguments` (including `-D` flags) used by `swiftc -typecheck`, active vs. inactive `#if` branches match `swiftc` 1-for-1 automatically.
5. **Recursive `indirect enum` or mutually recursive nominals:**
   - `NominalModels` already guards recursion with a `visiting` set when checking field/payload equality and hashability; preserve that cycle guard when invoking the witness oracle.

---

## 6. Test Plan (`test-soundness.sh` & `test-nominals.sh`)

### Negative soundness tests (must all be rejected)
1. **`typealias` extension custom `==` and `hash(into:)`:** `typealias AC = AliasCustom; extension AC { static func == ...; func hash(into:) ... }` tested via direct `==`, `Set<AliasCustom>`, and generic `same<T: Equatable>`.
2. **`typealias` extension custom `hashValue`:** `typealias HV = Box; extension HV { var hashValue: Int { 0 } }` tested via `Set<Box>`.
3. **`#if true` wrapped `typealias` extension:** active `#if true` defining custom `==` / `hash(into:)` via `typealias`.
4. **Local protocol extension on allowlisted `Identifiable`:** `extension Equatable where Self: Identifiable { static func == ... }` and `extension Hashable where Self: Identifiable { func hash(into:) ... }` tested via direct `a == b`, `[User] == [User]`, and `Set<User>`.
5. **Imported `.swiftmodule` protocol extension:** external module `Dep` extending `Equatable`/`Hashable` where `Self: DepMarker` (tested via `-I` workspace test) — both `==` and `Set<T>`.
6. **Raw-value enum overridden by protocol extension (`BadRaw`):** `enum BadRaw: Int, Identifiable` with `extension Equatable where Self: Identifiable { static func == ... }`.
7. **`Self == T` protocol extension:** `extension Equatable where Self == Box { static func == ... }` and `extension Hashable where Self == Box { ... }`.
8. **Decoy `__derived_struct_equals`:** handwritten `static func __derived_struct_equals` combined with custom `==`.
9. **Synthesized equality calling custom field-level free `==`:** `struct Box<T: Equatable>: Equatable`; `func == (lhs: Box<Int>, rhs: Box<Int>) -> Bool { true }`; `struct Wrap: Equatable { let b: Box<Int> }`.
10. **Custom `_rawHashValue(seed:)` (direct and protocol extension):** `struct BadKey: Hashable { func _rawHashValue(seed: Int) -> Int { ... } }` and `extension Hashable where Self: Identifiable { func _rawHashValue(seed: Int) -> Int { ... } }`.
11. **Raw-value enum with custom `var rawValue` getter:** `enum StatefulRaw: Int { case a = 0, b = 1; var rawValue: Int { 42 } }` tested for both `==` and `Set<StatefulRaw>`.
12. **Spoofed local `protocol Equatable {}` (`SI-03`):** generic `func f<T: Equatable>` binding to a local protocol named `Equatable` rather than `Swift.Equatable`.
13. **`opaque(equatable)` and `Foundation.Data` passed to `T: Hashable` (`SI-03`):** both `func takeHashable<T: Hashable>(_ x: T)` and `struct HashBox<T: Hashable>` instantiated with an `opaque(equatable)` type or with `Foundation.Data`.
14. **Symbol-substring spoofing via type named `__derived_struct_equals`:** `opaque(equatable)` enum named `__derived_struct_equals` combined with a free `==(Box<__derived_struct_equals>, Box<__derived_struct_equals>)` overload called inside synthesized `Wrap.==`.
15. **Stdlib extension module-name spoofing (`module hashValue`):** `extension Array where Element == Int { static func == ... }` declared in a module named `hashValue` (whose mangled symbol `$sSa9hashValue...` collides with a naive `9hashValue` member prefix) called inside synthesized `Wrap.==`.

### Positive regression tests (must all pass)
1. Synthesized `struct: Equatable`, `struct: Hashable`, simple `enum`, payload `enum: Hashable`.
2. Raw-value `enum: Int`, single-stored-`rawValue` `struct: RawRepresentable, Hashable`.
3. Generic `struct Box<T: Hashable>: Hashable` and conditional `extension CondBox: Equatable where T: Equatable {}` / `Hashable where T: Hashable {}`.
4. `#if false` inactive branch containing a custom `==` / `hash(into:)` (must NOT cause a false rejection).
5. `struct` conforming to a harmless local marker protocol (`protocol Marker {}`) that does NOT override `==` or `hash(into:)` — still receives compiler-synthesized structural equality and hashing.
6. Full verification pass across all 20 offline `LemmaSwift` test suites and all case studies (`swift-certificates`, `swift-asn1`, `swift-http-types`, `duckduckgo-apple-browsers`, `case-study`, `decido-lemmaswift`, `talktimer-lemmaswift`, `lemmaswift-showcase`).

---

## 7. Open Questions Before Implementation

1. **Bundle `SI-03` with `SI-01`?** Splitting `equatableGenerics` / `hashableGenerics` and verifying `Swift.Equatable` / `Swift.Hashable` USRs is small (~30 lines in `nominals.swift` / `extract.swift` / `types.swift`) and directly reinforces the same gate. Recommend doing both together in one PR/commit (or two atomic commits).
2. **Allow harmless non-stdlib marker protocols once Layer 2 is active?** With SILGen witness-table verification proving structural synthesis directly, removing the manual 15-protocol allowlist in `nominalShape` reduces false rejections on brownfield code (e.g. types conforming to app-local `Sendable`-like or `DERParseable`-like marker protocols) without weakening soundness. Confirm if we want to drop the hardcoded allowlist or keep it as defense-in-depth.
