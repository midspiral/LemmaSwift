# Design: `stubModules` and Compilation-Boundary Isolation (`D1`)

> **Status:** Implemented  
> **Reference:** [SUBSET.md §Contracts, ghost state, and workspaces](SUBSET.md#contracts-ghost-state-and-workspaces)  
> **Implementation:** [`tools/src/CLI/config.swift`](../tools/src/CLI/config.swift), [`tools/src/Compiler/sourcekit.swift`](../tools/src/Compiler/sourcekit.swift), [`tools/src/Trust/workspace.swift`](../tools/src/Trust/workspace.swift), [`tools/src/Frontend/resolve.swift`](../tools/src/Frontend/resolve.swift)  
> **Tests:** [`tools/test-compiler-context.sh`](../tools/test-compiler-context.sh), [`tools/test-opaque-types.sh`](../tools/test-opaque-types.sh), [`tools/test-soundness.sh`](../tools/test-soundness.sh)

## 1. Motivation

In brownfield, comments-only verification of real iOS/macOS applications, executable Swift files cannot be refactored or split to satisfy the verifier. A recurring pattern we hit immediately in `Signal-iOS` is **import pollution from unverified sibling code**: a pure, self-contained Swift function lives in a file that imports heavy third-party or app-internal modules at the top purely for *unrelated* declarations elsewhere in the same file.

Concrete examples from `Signal-iOS`:

- **`Data.removeFirstVarint() throws(VarintDecodingError) -> UInt64`** (`SignalServiceKit/Util/Data+SSK.swift:63-90`): uses only `Foundation.Data`, `UInt8`, `UInt64`, and its local error enum — yet line 7 has `import LibSignalClient` for sibling hex/crypto helpers.
- **`BackupNonce.MetadataHeader`** (`SignalServiceKit/Backups/Archiving/BackupNonceMetadataStore.swift:10-114`): pure framing parser/serializer (`from(prefixBytes:) throws(ParsingError)` ↔ `serializedBackupFilePrefix()`) — yet line 7 has `public import LibSignalClient` for `BackupNonceMetadataStore` at line 116.
- **`GroupCallRecordStatusTransitionManager`** (`SignalServiceKit/Calls/CallRecord/GroupCallRecordManager.swift:302-411`): pure enum state machine — yet line 6 has `public import LibSignalClient` for database/networking code at lines 1–298.
- **`BackupArchive.IncludedContentFilter`** (`SignalServiceKit/Backups/Archiving/BackupArchive+IncludedContentFilter.swift:10-105`): pure `UInt64` retention logic — yet line 6 has `import LibSignalClient`.

LemmaSwift already handles **same-module** sibling noise cleanly via `compilationSources` (files compiled by `swiftc` for typechecking only, never verified). However, `compilationSources` cannot satisfy an external `import SomeModule`: `swiftc -typecheck` aborts on line 6 with `no such module 'LibSignalClient'` before SourceKit can even inspect the verified declaration.

Passing real Xcode/SwiftPM `-I` and `-F` flags in `compilerArguments` is already supported by [sourcekit.swift](../tools/src/Compiler/sourcekit.swift) and remains the gold standard in a full CI build environment. In practice, however, requiring every contributor, reviewer, or offline verification checkout to fetch and compile Rust XCFrameworks, CocoaPods/SPM graphs, or multi-million-line Xcode targets just to verify a 25-line varint decoder is a major adoption barrier.

This document specifies **`stubModules`**: a small, general, **fail-closed** workspace mechanism for unreached external imports, paired with a symmetric isolation guardrail for `compilationSources`.

---

## 2. Alternatives Considered

| Approach | Comments-only? | Offline / fast? | Soundness & compiler fidelity | Verdict |
| --- | :---: | :---: | --- | --- |
| **1. Real `-I` / `-F` build flags** (`compilerArguments`) | Yes | No (needs full app build) | Exact upstream `.swiftmodule`s | **Gold standard in full CI** (supported) |
| **2. `stubModules` + fail-closed isolation guardrail** | Yes | Yes (~150 ms/stub) | Real `swiftc` + `sourcekitd` on unmodified `.swift`; mechanically proves verified code never touches stubbed modules | **Implemented for brownfield/offline workflows** |
| **3. AST declaration & `import` slicing** (strip file into temp copy) | Yes | Yes | Risky: deleting siblings perturbs overload resolution, breaks byte-offset snapshot validation in `CompilerSession`, and forces fragile pre-typecheck syntactic dependency graphs | **Rejected** |

---

## 3. Design

### 3.1 Workspace Configuration (`lemmaswift.toml`)

`[[modules]]` in [config.swift](../tools/src/CLI/config.swift) accepts an optional `stubModules` array:

```toml
[[modules]]
name = "SignalVarint"
sourceRoot = "."
proofRoot = "Proofs/SignalVarint"
integerModel = "swiftChecked"
sources = [
  "SignalServiceKit/Util/StreamTransform/Output/ChunkedOutputStreamTransform.swift",
  "SignalServiceKit/Util/Data+SSK.swift",
]
compilationSources = ["LemmaSwiftSupport/DataSSKSiblings.swift"]
stubModules = ["LibSignalClient:LemmaSwiftSupport/Modules/LibSignalClient.swift"]
compilerArguments = ["-sdk", "...", "-target", "arm64-apple-ios15.0-simulator"]
```

Validation rules:
- Each entry has the form `"<ModuleName>:<relative/path/to/Stub.swift>"` (requiring a `.swift` suffix).
- `<ModuleName>` must be a valid Swift module identifier, unique within the module's `stubModules`, and distinct from reserved system modules (`Swift`, `Foundation`, `Darwin`, `Glibc`, `Dispatch`, `CoreFoundation`) and the configured module's own `name`.
- The stub path must satisfy `safeRelativePath` (relative to the module's `sourceRoot`, no `..`, must not overlap `proofRoot` or `sources`).

### 3.2 Compilation Pipeline

Before invoking `swiftc -typecheck` and `sourcekitd` for a configured module ([workspace.swift](../tools/src/Trust/workspace.swift), [sourcekit.swift](../tools/src/Compiler/sourcekit.swift)):

1. Create a deterministic, ephemeral build directory (`tmpDir`) for the run (cleaned up on exit).
2. Compile each declared stub in listed order using the same `swiftc` executable and inherited context flags (`SwiftCompiler.stubCompilerArguments`: `-sdk`, `-target`, `-target-variant`, `-swift-version`, `-module-cache-path`, `-F`, `-Fsystem`, `-I`, `-D`, `-resource-dir`, `-clang-target`, `-working-directory`, plus `-I <tmpDir>`):
   ```text
   swiftc -emit-module -module-name <ModuleName> -parse-as-library \
     <inherited sdk/target flags> -I <tmpDir> \
     <stub.swift> -emit-module-path <tmpDir>/<ModuleName>.swiftmodule
   ```
   (Passing `-I <tmpDir>` allows later stubs in the list to import earlier stubs cleanly if needed.)
3. Prepend `-I <tmpDir>` to the module's `SwiftCompilationContext`, then run the normal unmodified `swiftc -typecheck` + `sourcekitd` pipeline on the original Swift sources.

### 3.3 Fail-Closed Isolation Guardrails (The Soundness Mechanism)

A naive `.swiftmodule` stub would be dangerous if a verified declaration accidentally called into it or relied on a stubbed type. Because SourceKit already reports `symbol.moduleName` and `symbol.typeUSR` on every resolved symbol ([sourcekit.swift](../tools/src/Compiler/sourcekit.swift)), LemmaSwift can enforce **mechanical isolation**:

1. **Rule 1 — Zero verified references to `stubModules` (except explicit `//@ extern opaque` types)**
   - For every `//@ verify` declaration (parameter/return types, generic constraints, body expressions/statements, and `//@` contract expressions), inspect every resolved `CompilerSymbol` (including `secondarySymbols` and modeled nominal/type references).
   - If **any** symbol has `moduleName ∈ stubModules`, or any `typeUSR` / canonical type originates from a stubbed module, **fail closed** with a source-located `TranslationError` naming the symbol and stub module — unless the symbol is an explicitly declared `//@ extern opaque(...)` type (or `==`/`!=` on an `opaque(equatable)` type; see [DESIGN_OPAQUE_TYPES.md](DESIGN_OPAQUE_TYPES.md)).
   - Result: a stub module can *only* satisfy unverified sibling declarations (and explicitly audited opaque type identities) — never arbitrary code or types inside a verified declaration.

2. **Rule 2 — Symmetric guardrail for `compilationSources`**
   - `compilationSources` lets unverified sibling files supply same-module type declarations, stored fields, memberwise initializers, and `static let` constants (`NominalCatalog` in `resolve.swift`), but `translateModuleCore` only extracts `//@ verify` and `//@ extern` declarations from `sources` — any `//@ extern` declaration placed in a `compilationSources`-only file is ignored and must live in `sources` to be called by verified code.
   - Any reference from a `//@ verify` declaration to an unverified function, method, computed property, or custom initializer declared in `compilationSources` is rejected fail-closed (so `dafny audit` always reports 100% of the trust boundary).

3. **Rule 3 — No retroactive extensions on modeled stdlib / Foundation types or protocols in stub modules**
   - Because a stub only runs at compile time (the real upstream module executes at runtime), an `extension` on a modeled stdlib/Foundation type or protocol in a stub can silently diverge from runtime without necessarily tripping Rule 1:
     - **Shadowing / overload hijacking:** adding operators or members to `Int`, `Array`, `Data`, `String`, etc. can alter overload resolution or hide standard semantics that LemmaSwift hardcodes in Dafny.
     - **Witness / conformance interference:** extending `Equatable`, `Hashable`, `Comparable`, `Sequence`, `Collection`, `BinaryInteger`, `Error`, `Codable`, etc. — or adding retroactive conformances (`extension Int: SomeProto`) — can inject default `==`/`hash(into:)` witnesses or change conditional conformances across the verified module.
   - **Enforcement (syntactic + compiler-backed semantic):**
     1. *Fast pre-check:* before `swiftc -emit-module`, reject direct/sugared extensions of modeled types and protocols (`Int*`, `UInt*`, `Bool`, `String`, `Substring`, `Character`, `UnicodeScalar`, `Array`, `ArraySlice`, `Set`, `Dictionary`, `Optional`, `Result`, `Data`, `UUID`, `Range`, `ClosedRange`, `Sequence`/`Collection` hierarchy, `BinaryInteger`/`Numeric` hierarchy, `Equatable`, `Hashable`, `Comparable`, `Error`, `Custom*StringConvertible`, `Codable`/`Encodable`/`Decodable`).
     2. *Compiler-backed semantic check:* whenever a stub declares any `extension`, open a `CompilerSession` on the compiled stub and inspect both `indexsource` `decl.extension.*` USRs and `cursorinfo` `typeUSR`s. This closes `typealias` bypasses (`public typealias MyInt = Int; extension MyInt { ... }`), including chained, nested (`NS.MyArr`), generic (`MyOpt<T>`), protocol (`MyEq`), `Unicode.Scalar`, `Foundation.Data`/`UUID`, conformance-only, empty, `#if`-wrapped, and cross-stub (`StubA` → `StubB`) aliases.
   - **Settled boundary for unmodeled types:** extensions on **unmodeled** external types (such as `Foundation.URL`, `NSObject`, or `UIView`) and on types declared by the stub itself remain permitted so unverified sibling code in brownfield files can typecheck cleanly. If unverified siblings rely on an upstream retroactive conformance on a modeled type (e.g., `extension Bool: DERImplicitlyTaggable`), keep the stub helper unconstrained (e.g., generic `<T>`) rather than extending `Bool`.

### 3.4 Manifest, Freshness, and Upgrade Path to Full CI

- **Proof manifest & freshness**: `proof-manifest.json` records the configured `"Name:rel/path.swift"` entries under `configuration.stubModules` and hashes each stub file under `compilation.dependencyHashes` (keyed by resolved absolute path). Editing a stub invalidates `lemmaswift freshness`, and `lemmaswift check` prints a clear one-line notice listing active `stubModules` (analogous to `dafny audit` visibility).
- **Zero-diff upgrade to real builds**: When running in a full Xcode/SPM CI environment where `LibSignalClient.xcframework` or `SignalServiceKit.swiftmodule` is built, drop `stubModules` from `lemmaswift.toml` and pass the real `-F` / `-I` flags in `compilerArguments`. Neither the verified Swift annotations nor the generated/authored Dafny proofs change by a single line.

---

## 4. Soundness Scope & Honest Residual Assumptions

- **What is mechanically guaranteed**:
  - The unmodified original `.swift` file is parsed and typechecked by the real `swiftc` and `sourcekitd` toolchain.
  - Zero verified declarations reference any symbol, operator, or type from any stubbed module.
  - Every trusted boundary referenced by verified code must be an explicit `//@ extern` visible to `dafny audit`.
- **Residual assumption (retroactive stdlib shadowing)**:
  - Offline verification with `stubModules` assumes that the *real* upstream module (`LibSignalClient`, etc.) does not declare a retroactive extension that shadows a stdlib/Foundation method called by a verified declaration (for example, shadowing `Foundation.Data.removeFirst()`).
  - Running `lemmaswift check` against the real built modules via `-F` / `-I` in CI closes even this assumption.
- **Opaque external types:**
  - `stubModules` never silently models external types. If a verified function intentionally accepts and compares an external `Equatable`/`Hashable` identity type (e.g., `LibSignalClient.Aci` or `SwiftASN1.ASN1ObjectIdentifier`), it must be declared with an explicit, `dafny audit`-visible `//@ extern opaque(...)` annotation ([DESIGN_OPAQUE_TYPES.md](DESIGN_OPAQUE_TYPES.md)).

---

## 5. Implementation & Test Coverage

- **Implementation files**:
  - [tools/src/CLI/config.swift](../tools/src/CLI/config.swift): parse and validate `stubModules` on `ModuleConfiguration`.
  - [tools/src/Compiler/sourcekit.swift](../tools/src/Compiler/sourcekit.swift): compile `stubModules` into a temp `-I` directory using inherited context flags; check `typeUSR` / `moduleName` ownership.
  - [tools/src/Trust/workspace.swift](../tools/src/Trust/workspace.swift): build module stubs during `gen`/`check`/`freshness`, include stub hashes in `proof-manifest.json`, and log active `stubModules`.
  - [tools/src/Frontend/resolve.swift](../tools/src/Frontend/resolve.swift): enforce Rules 1–3 during resolution.
- **Test matrix** (in [`tools/test-compiler-context.sh`](../tools/test-compiler-context.sh), [`tools/test-opaque-types.sh`](../tools/test-opaque-types.sh), and [`tools/test-soundness.sh`](../tools/test-soundness.sh)):
  1. *Positive*: File with `import FakeExternal` used only by an unverified sibling verifies cleanly when `FakeExternal` is in `stubModules`; `lemmaswift freshness` passes.
  2. *Negative (Rule 1 — call)*: Verified function calling a function from `FakeExternal` is rejected fail-closed.
  3. *Negative (Rule 1 — type)*: Verified function taking/returning a type from `FakeExternal` is rejected fail-closed.
  4. *Negative (Rule 2 — `compilationSources`)*: Verified function calling a non-`//@ extern` helper from `compilationSources` is rejected fail-closed.
  5. *Negative (Rule 3 — retroactive extension)*: Stub file containing `extension Array` or `extension Data` is rejected fail-closed.
  6. *Freshness*: Modifying a stub file causes `lemmaswift freshness` to report stale artifacts.

---

## 6. Settled Design Decisions

1. **Config spelling:** Uses inline `"ModuleName:path/to/Stub.swift"` strings in `lemmaswift.toml`.
2. **Rule 3 strictness:** Stub modules forbid extensions (direct or via `typealias`) on **modeled** stdlib/Foundation types and protocols, while permitting extensions on **unmodeled** external types (e.g., `Foundation.URL`) and stub-local types.
3. **Audit reporting:** Active `stubModules` are recorded in `proof-manifest.json` (with SHA-256 content hashes) and printed in `lemmaswift check` output.
