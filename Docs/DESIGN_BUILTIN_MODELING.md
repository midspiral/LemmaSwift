# Design: Builtin Operation Modeling, Safety Obligations, and Zero-Hidden-Axioms (`EN-18`, `SI-28`)

> **Status:** Implemented (`EN-18` & `SI-28` shipped in [`tools/src/Core/builtins.swift`](../tools/src/Core/builtins.swift); unconditional prelude trimming & deferred broad Foundation models remain future work)  
> **Related Issues:** [`SI-24`, `SI-25`, `SI-26`/`SI-28`, `EN-18`](ISSUES.md#8-selected-resolved-soundness-issues) *(resolved)*, [Part II Enhancements](ISSUES.md#part-ii-non-soundness-bugs-friction--enhancements-en-)  
> **Related Docs:** [DESIGN_ARCHITECTURE.md](DESIGN_ARCHITECTURE.md), [DESIGN_SWIFT_CHECKED.md](DESIGN_SWIFT_CHECKED.md), [DESIGN_SWIFT_STRINGS.md](DESIGN_SWIFT_STRINGS.md), [DESIGN_SLICES_AND_INDICES.md](DESIGN_SLICES_AND_INDICES.md)  
> **Implementation:** [`tools/src/Core/builtins.swift`](../tools/src/Core/builtins.swift), [`tools/src/Core/ir.swift`](../tools/src/Core/ir.swift), [`tools/src/Frontend/expressions-stdlib.swift`](../tools/src/Frontend/expressions-stdlib.swift), [`tools/src/Frontend/expressions.swift`](../tools/src/Frontend/expressions.swift), [`tools/src/Frontend/statements.swift`](../tools/src/Frontend/statements.swift), [`tools/src/Core/transform.swift`](../tools/src/Core/transform.swift), [`tools/src/Core/dafny.swift`](../tools/src/Core/dafny.swift), [`tools/src/Core/dafny-support.swift`](../tools/src/Core/dafny-support.swift), [`tools/src/Core/text.swift`](../tools/src/Core/text.swift)

> [!IMPORTANT]
> **Current Shipped Design vs. History:**
> - **Shipped today (Alternative 1 + `SI-28`):** [`tools/src/Core/builtins.swift`](../tools/src/Core/builtins.swift) (616 LOC) governs all **121 active `BuiltinOp`s** (`0` dead) via an exhaustive `BuiltinDescriptor` table, `executablePreconditions`, and `validateVerificationFunctions`; all 7 `SI-26` missing `moduleName` gaps are closed (`test-soundness.sh` `52a–52p`), and `dafnyKeywords` is synced.
> - **Still open (optional polish):** Migrating remaining unconditional prelude helpers to on-demand emission, generating `dafnyKeywords` from `BuiltinSupportFeature`, adding `(byte as SwiftUInt8)` to `.dataAppendByte`, and deciding any future broad Foundation models under **Option 3A** (zero hidden axioms in `__LemmaSwiftSupport.dfy`).
> - **Preserved history below:** §2.3 retains the pre-`EN-18` 7-file coordination map, §3.1 retains the original 7-item `SI-26` audit that drove `SI-28`, and §4–§5 preserve all design alternatives and rollout milestones.

---

## 1. Purpose

LemmaSwift models **121 `BuiltinOp` operations** (plus 8 `CollectionClosureOp`s and primitive `.binary`/`.unary` operators) governed by the exhaustive `BuiltinDescriptor` table in [`tools/src/Core/builtins.swift`](../tools/src/Core/builtins.swift) (616 LOC). Previously, adding a single stdlib or Foundation builtin required coordinating **5 to 7 disconnected files** with no compile-time enforcement of:

1. **Compiler-binding authority (`SI-26`/`SI-28`):** Does the recognized call/member/operator actually resolve to `Swift` or `Foundation` (and not a shadowing local function or retroactive extension)?
2. **Operand evaluation policy (`SI-24`):** Which arguments are eager vs. lazy (`@autoclosure`), in what left-to-right order are they evaluated, and are any arguments dropped?
3. **Representation invariants (`SI-25`):** Does the operation reset `startIndex` to `0` (construction) or preserve/shift `startIndex` (mutation/slicing)? Does it normalize `Set<Data>`/`Dictionary<Data, V>` keys?
4. **Integer-model & text-profile preconditions (`EN-23`):** Do the executable `assert`s in `builtins.swift` / `transform.swift` match the `requires` of the Dafny helper in **both** `swiftChecked` and `mathematical` modes?
5. **Support prelude & keyword hygiene (`EN-22`):** Is the helper emitted on demand via `DafnySupportNeeds`, registered in `dafnyKeywords`, and **100% axiom-free**?

This document records the shipped `Core/builtins.swift` design, resolved cleanup items, remaining minor inconsistencies, and the zero-hidden-axioms policy for deferred non-constructive Foundation models (Base64 decode, `String(repeating:count:)`, `String.replacingOccurrences(of:with:)`).

---

## 2. Current Pipeline & Inventory (`tools/src/`)

### 2.1 Exact `BuiltinOp` Inventory (`ir.swift:174-315`) — 121 Cases (0 Dead)

All 5 dead legacy cases (`resultIsSuccess`, `resultValue`, `resultError`, `textDescribeInt`, `textDescribeBool`) were deleted:

| Category | Count | Notes |
| --- | :---: | --- |
| Core / control / meta | 4 | — |
| Optional | 4 | — |
| Result | 2 | Dead `resultIsSuccess`/`Value`/`Error` deleted |
| Integers & fixed-width | 13 | Includes `fixedTruncatingIfNeeded` |
| Ranges | 7 | — |
| `Foundation.Data` | 26 | Includes `dataUnknownStartIndex` |
| Collections, Arrays & Sequences | 16 | — |
| Sets | 11 | — |
| Dictionaries | 7 | — |
| Characters & Text | 31 | Dead `textDescribe*` deleted; includes `textIndexEqual` |
| **Total** | **121** | **0 dead cases** |

### 2.2 Shipped Architecture (`tools/src/Core/builtins.swift`)

`Core/builtins.swift` centralizes builtin contracts via an exhaustive `BuiltinOp.descriptor: BuiltinDescriptor` table (arity, evaluation policy, `DataIndexContract` including `readsRelativeToStartIndex` / `readsBytesOnly`, `closureSafety`, `BuiltinSupportFeature`, and `textProfileOp`), an exhaustive `executablePreconditions` emitter invoked by `transform.swift:544-549`, and `validateVerificationFunctions` (which enforces arity, `String.Index` locality, and Core IR invariants before Dafny emission).

### 2.3 Historical Baseline: The Seven Places a New Builtin Had to Touch Before `EN-18`

Before `Core/builtins.swift` landed, the pipeline had **123 `BuiltinOp` cases (5 dead)** and adding a single builtin required manually coordinating **seven disconnected files** with no compile-time check:
1. **`ir.swift`:** Add a `BuiltinOp` case with an untyped positional `[VerificationExpression]` argument list.
2. **Frontend recognition:** `expressions-stdlib.swift`, `expressions.swift`, or `statements.swift`, plus `text.swift` (`TextProfile.require`) and `expressions-stdlib.swift` (`requireTotalClosureBody`).
3. **Executable preconditions:** `transform.swift` (`builtinExpression` → `emitBuiltinPreconditions`) or statement-level lowering.
4. **Pure logical emission:** `dafny.swift` (`DafnyContext.builtin`, `fixedIntBuiltin`, `dataBuiltin`, `collectionBuiltin`, `parseIntBuiltin`) or `text.swift` (`dafnyTextOperation`).
5. **On-demand support collection:** `dafny-support.swift` (`DafnySupportNeeds` — 20 separate flags/sets).
6. **Constructive Dafny prelude:** `dafny-support.swift` or `text.swift`.
7. **Identifier collision reservation:** `dafny.swift` (`dafnyKeywords`).

---

## 3. Audit Status: Historical Resolved Gaps vs. Remaining Polish

### 3.1 Historical `SI-26` Missing `moduleName` Audit & Cleanup *(Resolved in `SI-28` & `EN-18`)*

Before `SI-28`, several older recognition paths matched syntactically by name and type without checking `session.symbol(at:).moduleName == "Swift" || "Foundation"`. All seven gaps are now closed and regression-tested in `tools/test-soundness.sh` (`52a–52p`):
- ~~**`Data` constructors & `self.init` builtins**~~ *(Fixed)*
- ~~**`Data.prefix` & `Data.dropFirst`**~~ *(Fixed — previously sat right below `Data.starts(with:)` which did check `moduleName`)*
- ~~**`Data` member properties** (`dataMemberAccess` accepted `binding` and previously ignored `binding.moduleName`)~~ *(Fixed)*
- ~~**`Data` mutations** (`collectionMutationCall` previously fetched `binding` and dropped it before calling `dataMutationCall`)~~ *(Fixed)*
- ~~**`Data + Data` / `Data + [UInt8]`** (previously skipped `requireSwiftOperator`, unlike `Array +`, `String +`, and `Data ==`)~~ *(Fixed)*
- ~~**`Array(...)`, `Dictionary()`, `String(...)`/`Substring(...)`, `Set(dict.keys)`, `dict.keys.contains`, `zip(...).map`'s `.map`**~~ *(Fixed)*
- ~~**`Range` / `ClosedRange` properties and subscripts on `Dictionary`, `String`, `Data`, and `Array[range]`** (previously only `Array[Int]` verified `Swift` USR `s:SayxSicip`)~~ *(Fixed)*

Also resolved from the initial audit:
- **5 dead `BuiltinOp` cases deleted:** `resultIsSuccess`, `resultValue`, `resultError`, `textDescribeInt`, `textDescribeBool` (`121` active cases, `0` dead).
- **`dafnyKeywords` synced (`dafny.swift:330-362`):** Added `SeqFirstIndexFrom` and `MapKeysUnionBound` and removed ~30 deleted legacy symbols (`UTF8ScalarLength`, `NFC`, `Flatten`, `GraphemeCount`, `Clusters`, `IntToString`, `BoolToString`, `SeqMap`, etc.).

### 3.2 Remaining Minor Inconsistencies *(Open Polish)*
- **Unconditional vs. checked length bounds:** `.textConcat` and `.textAppendChar` assert `<= Int64Max` unconditionally (matching `SwiftText`), whereas `.arrayConcat`, `.arrayRepeating`, `.arrayInsertAt`, `.setUnion`, `.dictionaryUpdateKey`, and `.data*` upper bounds are gated by `context.checked`.
- **Explicit `assert` vs. implicit helper `requires`:** Some conversions/ops rely on Dafny helper preconditions or subset-type obligations (`AsUInt8`, `BitShlInt`, `SwiftSet`, `SwiftMap`) rather than redundant explicit `assert`s.
- **`.fixedAddOverflow` / `.fixedSubOverflow` (`dafny.swift:732-739`):** Wrap `.int` at 64-bit `Int64` bounds even in `mathematical` mode.
- **`.dataAppendByte` vs. `.dataInsertByte` (`dafny.swift:779-782`):** `.dataInsertByte` emits `[(byte as SwiftUInt8)]` while `.dataAppendByte` omits the cast.
- **Unconditional prelude helpers (`dafny-support.swift:131-225,402,468-474`):** `JSTruncDiv`, `JSRem`, `DropFirst`, `PrefixSeq`, `SuffixSeq`, `Perm`, `SeqFilter`, `SeqFirst`, `SeqFirstIndexFrom`, `SeqFirstIndex`, `Option`, `SwiftResult`, `MapAddUnique`, `SwiftText`, `ConcatString`, `TextSequenceContains`, `SwiftUInt8`, `AsUInt8` (~20 baseline obligations per module) are still emitted unconditionally rather than on demand, and `dafnyKeywords` is maintained manually rather than generated from `BuiltinSupportFeature`.

### 3.3 Zero-Hidden-Axioms Policy & Deferred Broad Models (`wip/keepassium-broad-models`)
- **Current invariant (strictly upheld on `main`):** `__LemmaSwiftSupport.dfy` contains **zero `{:axiom}` declarations** and **zero bodyless builtin functions** (only user-declared `//@ extern opaque(...)` emits `type {:axiom}`). Every builtin helper has a constructive, Dafny-verified definition, so `dafny audit` reports **0 findings** for any pure verified module that doesn't use `//@ extern`, `//@ assume`, or `//@ assume_final`.
- **Why `Data` Base64 decoding was deferred off `main`:** `Foundation.Data(base64Encoded:)` on Apple platforms has subtle non-RFC-4648 quirks (whitespace/padding tolerance), so the prototype on `wip/keepassium-broad-models` emitted `function {:extern} {:axiom} Base64DecodeString` directly into `__LemmaSwiftSupport.dfy` — even for encoding-only programs! That violated both the zero-hidden-axioms invariant and `auditStagedModule` reconciliation (`workspace.swift:778-782`).
- **Why `StringRepeat` / `StringReplaceAll` were deferred:** They had an `EN-23` `mathematical`-mode precondition mismatch (helper `requires <= Int64Max` unconditionally while `transform.swift` asserted only under `context.checked`), and `StringReplaceAll`'s recursive opaque definition exceeded 15s verification timeouts.

---

## 4. Design Alternatives for `EN-18`

### Alternative 1: Declarative Builtin Specification Table (`BuiltinDescriptor`) — *(Chosen & Shipped in `Core/builtins.swift`)*
Introduce a central `struct BuiltinDescriptor` table (in a new `tools/src/builtins.swift` or alongside `BuiltinOp` in `ir.swift`) keyed exhaustively over `BuiltinOp` (via a Swift `switch op` with **no `default:`** so the compiler forces every new `BuiltinOp` to declare its contract!):

```swift
enum EvaluationPolicy {
  case eagerAll                               // evaluate every operand left-to-right
  case eagerWithLazy(lazyIndices: Set<Int>)   // e.g. runtimeAssert message, short-circuit ops
  case nondeterministic                       // e.g. Int.random(in:)
}

enum DataIndexContract {
  case notApplicable
  case constructsZeroOrigin                   // Data(), Data(bytes), Data(count:)
  case preservesReceiverStartIndex            // append, insert, concat, prefix, sliceTo
  case shiftsReceiverStartIndex               // slice, sliceFrom, dropFirst, removeFirst
  case comparesBytesOnly                      // ==, starts(with:)
  case normalizesKeyToZero                    // Set<Data>, Dictionary<Data, V>
}

enum PreconditionMode {
  case none
  case always(PreconditionEmitter)            // same in swiftChecked & mathematical
  case split(always: PreconditionEmitter?, checkedOnly: PreconditionEmitter?)
}

struct BuiltinDescriptor {
  let arity: Int?                             // nil for variadic (set/dict/tuple literals)
  let roleNames: [String]                     // e.g. ["receiver", "byte", "index"]
  let evaluation: EvaluationPolicy
  let dataIndex: DataIndexContract
  let preconditions: PreconditionMode
  let closureSafe: ClosureSafety              // .total | .conditional | .forbidden(reason)
  let supportNeeds: [SupportFeature]          // drives DafnySupportNeeds + dafnyKeywords!
  let textProfileOp: String?                  // drives TextProfile.require
}
```

**What this buys immediately:**
- **Compile-time completeness:** Adding a `BuiltinOp` case without specifying its arity, operand roles, evaluation policy, `Data` `startIndex` contract, `swiftChecked`/`mathematical` preconditions, closure totality, and `DafnySupportNeeds` becomes a **Swift compile error**!
- **Single source of truth for `DafnySupportNeeds` and `dafnyKeywords`:** Emitted support symbols and reserved keywords are generated from the same `SupportFeature` registry — eliminating `dafnyKeywords` drift (`EN-22` / `SeqFirstIndexFrom`) and making it trivial to move the remaining unconditional helpers (`SeqFilter`, `Perm`, `DropFirst`, etc.) to on-demand emission.
- **No more accidental `startIndex` resets (`SI-25`):** Construction vs. mutation/slicing is explicitly typed in `DataIndexContract`, with a dedicated typed builder (`dataMutation(.dataInsertByte, receiver: ..., ...)` vs. `dataConstruction(.dataFromBytes, ...)`).
- **No more `swiftChecked` / `mathematical` drift (`EN-23`):** Helper `requires` and `transform.swift` `assert`s share the same `PreconditionMode` specification.
- **Zero performance or IR churn:** `VerificationExpression.builtin` stays compact; we can roll out `BuiltinDescriptor` incrementally starting with `Data` ops and `runtimeAssert` (per `EN-18`'s acceptance criteria), then cover all 123 cases.

### Alternative 2: Strongly-Typed Per-Category IR Enums (Replace `BuiltinOp` + `[VerificationExpression]`) *(Not Chosen as Full Replacement)*
Replace `.builtin(BuiltinOp, [VerificationExpression], VerificationType)` with domain-specific typed IR enums (`.dataOp(DataOp)`, `.textOp(TextOp)`, `.intOp(IntOp)`, `.collectionOp(CollectionOp)`), where each enum case has named fields (`case insertByte(receiver: ..., byte: ..., index: ...)`).

- **Pros:** Eliminates positional `[VerificationExpression]` arrays and arity checks completely; Swift pattern matching prevents operand swaps.
- **Cons:** Large churn across `ir.swift`, `forEachChild`, `transform.swift`, `dafny.swift`, and `dafny-support.swift` (123 cases touching every AST visitor), and still does not by itself force `moduleName` checks, `closureSafe`, or `DafnySupportNeeds` without also having a descriptor table.
- **Verdict:** Works best as a **companion** to Alternative 1 (typed smart-constructor helpers like `VerificationExpression.dataInsertByte(receiver:byte:index:)` over `.builtin`, without blowing up `VerificationExpression`'s enum size).

### Alternative 3: Policy for Non-Constructive / Axiomatized Stdlib Models (Base64 Decode, Crypto, Regex)
When a Foundation/stdlib API cannot be given a constructive, bit-exact Dafny definition (e.g. `Data(base64Encoded:)` with Apple's padding quirks):
- **Option 3A (Strict zero-hidden-axioms — *Current Policy on `main`*):** Never emit `{:axiom}` in `__LemmaSwiftSupport.dfy`. Model only constructive operations as builtins (e.g. RFC 4648 `Data.base64EncodedString()` *can* be constructive and on-demand), and require users who need `Data(base64Encoded:)` to declare an explicit `//@ extern` wrapper (which `dafny audit` surfaces transparently).
- **Option 3B (Opt-in audited stdlib axioms):** Allow explicitly opted-in stdlib axioms via a `lemmaswift.toml` flag (e.g. `auditedFoundationModels = ["base64Decode"]`), emitting a separate `__LemmaSwiftFoundationAxioms.dfy` authorized in `auditStagedModule` and visibly reported by `dafny audit`.
- **Option 3C (Hidden axioms in `__LemmaSwiftSupport.dfy`):** Emit `{:extern} {:axiom}` silently in `__LemmaSwiftSupport.dfy` (what `wip/keepassium-broad-models` did). **Rejected** — silently breaks the zero-hidden-axioms guarantee and contaminates encoding-only modules.

---

## 5. Rollout Plan & Current Status

1. **Immediate hygiene *(Completed in `SI-28`/`EN-18`)*:**
   - [x] Delete the 5 dead `BuiltinOp` cases (`resultIsSuccess`, `resultValue`, `resultError`, `textDescribeInt`, `textDescribeBool`).
   - [x] Close the `SI-26` residual module-check gaps on `Data` constructors/prefix/dropFirst/properties/mutations/`+` and `Range`/collection constructors/subscripts (`test-soundness.sh` `52a–52p`).
   - [x] Add `SeqFirstIndexFrom` and `MapKeysUnionBound` to `dafnyKeywords` and remove the ~30 dead legacy keyword entries.
   - [ ] Add `(byte as SwiftUInt8)` to `.dataAppendByte` (matching `.dataInsertByte`) if needed for checked literals.
2. **Core `EN-18` implementation *(Core Completed; Prelude Polish Open)*:**
   - [x] Shipped `BuiltinDescriptor`, `executablePreconditions`, and `validateVerificationFunctions` exhaustively across all 121 `BuiltinOp` cases in [`tools/src/Core/builtins.swift`](../tools/src/Core/builtins.swift).
   - [ ] Drive `dafnyKeywords` from `BuiltinSupportFeature` and move remaining unconditional prelude helpers (`SeqFilter`, `Perm`, `DropFirst`, etc.) to on-demand emission.
3. **Broad models follow-up (`wip/keepassium-broad-models`) *(Deferred / Open)*:**
   - [ ] Follow Option 3A: land constructive `base64EncodedString()` separately (only emitting `Base64EncodeBytes` on demand, zero axioms), keep `Data(base64Encoded:)` as user `//@ extern` (or Option 3B if explicitly opted in), and fix `StringRepeat`/`StringReplaceAll` `mathematical`-mode preconditions and solver performance before merging.

---

## 6. Open Questions

1. For non-constructive Foundation APIs like `Data(base64Encoded:)`, do you prefer **Option 3A** (never put axioms in `__LemmaSwiftSupport.dfy`; use `//@ extern` in user/support Swift) or **Option 3B** (explicit opt-in flag in `lemmaswift.toml`)?
2. Should we migrate unconditional helpers in `__LemmaSwiftSupport.dfy` (`JSTruncDiv`, `DropFirst`, `SeqFilter`, `Perm`, etc.) to on-demand emission via `BuiltinDescriptor`, knowing it reduces per-file Z3 obligations but causes a one-time `.dfy.gen` refresh on case studies?
3. Should `.fixedAddOverflow`/`.fixedSubOverflow` on `Int` remain 64-bit even in `mathematical` mode, or be rejected in `mathematical` mode (since unbounded mathematical `Int` cannot overflow)?
