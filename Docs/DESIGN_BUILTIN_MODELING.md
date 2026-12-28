# Design: Builtin Operation Modeling, Safety Obligations, and Zero-Hidden-Axioms (`EN-18`)

> **Status:** Design Review (Draft)  
> **Related Issues:** [`EN-18`](ISSUES.md#en-18-make-builtin-evaluation-and-representation-obligations-explicit), [`SI-24`](ISSUES.md#8-selected-resolved-soundness-issues), [`SI-25`](ISSUES.md#8-selected-resolved-soundness-issues), [`SI-26`](ISSUES.md#summary-table-open-non-soundness-issues--enhancements), [`EN-22`](ISSUES.md#summary-table-open-non-soundness-issues--enhancements), [`EN-23`](ISSUES.md#summary-table-open-non-soundness-issues--enhancements)  
> **Related Docs:** [DESIGN_ARCHITECTURE.md](DESIGN_ARCHITECTURE.md), [DESIGN_SWIFT_CHECKED.md](DESIGN_SWIFT_CHECKED.md), [DESIGN_SWIFT_STRINGS.md](DESIGN_SWIFT_STRINGS.md), [DESIGN_SLICES_AND_INDICES.md](DESIGN_SLICES_AND_INDICES.md)  
> **Implementation:** [`tools/src/Core/ir.swift`](../tools/src/Core/ir.swift), [`tools/src/Frontend/expressions-stdlib.swift`](../tools/src/Frontend/expressions-stdlib.swift), [`tools/src/Frontend/expressions.swift`](../tools/src/Frontend/expressions.swift), [`tools/src/Frontend/statements.swift`](../tools/src/Frontend/statements.swift), [`tools/src/Core/transform.swift`](../tools/src/Core/transform.swift), [`tools/src/Core/dafny.swift`](../tools/src/Core/dafny.swift), [`tools/src/Core/dafny-support.swift`](../tools/src/Core/dafny-support.swift), [`tools/src/Core/text.swift`](../tools/src/Core/text.swift)

---

## 1. Purpose

LemmaSwift currently models **123 `BuiltinOp` operations** (plus 8 `CollectionClosureOp`s and primitive `.binary`/`.unary` operators). Recent soundness and release audits uncovered a recurring structural failure mode: adding a single stdlib or Foundation builtin requires coordinating **5 to 7 disconnected files**, and nothing in the type system or IR forces the author to explicitly declare:

1. **Compiler-binding authority (`SI-26`):** Does the recognized call/member/operator actually resolve to `Swift` or `Foundation` (and not a shadowing local function or retroactive extension)?
2. **Operand evaluation policy (`SI-24`):** Which arguments are eager vs. lazy (`@autoclosure`), in what left-to-right order are they evaluated, and are any arguments dropped?
3. **Representation invariants (`SI-25`):** Does the operation reset `startIndex` to `0` (construction) or preserve/shift `startIndex` (mutation/slicing)? Does it normalize `Set<Data>`/`Dictionary<Data, V>` keys?
4. **Integer-model & text-profile preconditions (`EN-23`):** Do the executable `assert`s in `transform.swift` match the `requires` of the Dafny helper in **both** `swiftChecked` and `mathematical` modes?
5. **Support prelude & keyword hygiene (`EN-22`):** Is the helper emitted on demand via `DafnySupportNeeds`, does it match the exact helper names (`AsSwiftUInt16`, not `AsUInt16`), is its global Dafny symbol registered in `dafnyKeywords`, and is it **100% axiom-free**?

This document audits the current builtin pipeline, lists concrete inconsistencies found across the 123 existing operations, and proposes concrete structural alternatives for `EN-18` (including a principled policy for deferred broad models like Base64, `String(repeating:count:)`, and `String.replacingOccurrences(of:with:)` on `wip/keepassium-broad-models`).

---

## 2. Current Pipeline & Inventory (`tools/src/`)

### 2.1 Exact `BuiltinOp` Inventory (`ir.swift:158-301`) — 123 Cases

| Category | `ir.swift` Lines | Count | Dead / Unreachable Cases |
| --- | --- | :---: | --- |
| Core / control / meta | `159-163` | 4 | — |
| Optional | `165-169` | 4 | — |
| Result | `171-176` | 5 | **3 dead:** `resultIsSuccess`, `resultValue`, `resultError` |
| Integers & fixed-width | `178-191` | 13 | — |
| Ranges | `193-200` | 7 | — |
| `Foundation.Data` | `202-227` | 25 | — |
| Collections, Arrays & Sequences | `229-244` | 15 | — |
| Sets | `246-257` | 11 | — |
| Dictionaries | `259-266` | 7 | — |
| Characters & Text | `268-300` | 32 | **2 dead:** `textDescribeInt`, `textDescribeBool` (also lack Dafny defs) |
| **Total** | `158-301` | **123** | **5 dead cases** |

### 2.2 The Seven Places a New Builtin Must Touch Today

1. **`ir.swift:158-301`:** Add a `BuiltinOp` case with an untyped positional `[VerificationExpression]` argument list.
2. **Frontend recognition:** `expressions-stdlib.swift` (calls), `expressions.swift` (properties, subscripts, operators), or `statements.swift` (mutations, `runtimeAssertStatements`, `dataSelfInitStatements`), plus `text.swift:43-68` (`TextProfile.require`) if it is a text op, and `expressions-stdlib.swift:1269-1310` (`requireTotalClosureBody`) if it can trap inside a collection closure.
3. **Executable preconditions:** `transform.swift:442-550` (`builtinExpression` → `emitBuiltinPreconditions`), or statement-level lowering at `transform.swift:70-87, 165-186` for direct mutation IR nodes.
4. **Pure logical emission:** `dafny.swift:555-817` (`DafnyContext.builtin`, `fixedIntBuiltin`, `dataBuiltin`, `collectionBuiltin`, `parseIntBuiltin`) or `text.swift:116-177` (`dafnyTextOperation`).
5. **On-demand support collection:** `dafny-support.swift:3-185` (`DafnySupportNeeds` — currently 20 flags/sets).
6. **Constructive Dafny prelude:** `dafny-support.swift:199-838` or `text.swift:179-231`.
7. **Identifier collision reservation:** `dafny.swift:282-313` (`dafnyKeywords`).

---

## 3. Concrete Inconsistencies Found in the Current Codebase

### 3.1 Missing Compiler-Symbol (`moduleName`) Checks (`SI-26` Residual Sweep)
While most newer builtins verify `session.symbol(at:).moduleName == "Swift" || "Foundation"`, several older paths still match syntactically by name and type alone:
- **`Data` constructors & `self.init` builtins** (`expressions-stdlib.swift:286-323`, `statements.swift:279-302`).
- **`Data.prefix` & `Data.dropFirst`** (`expressions-stdlib.swift:337-352`) — right below `Data.starts(with:)` (`331-332`) which *does* check `moduleName`.
- **`Data` member properties** (`expressions.swift:745-761` — `dataMemberAccess` accepts `binding` as a parameter and ignores `binding.moduleName`).
- **`Data` mutations** (`statements.swift:1469, 1495-1528` — `collectionMutationCall` fetches `binding` at `1448` and drops it before calling `dataMutationCall`).
- **`Data + Data` / `Data + [UInt8]`** (`expressions.swift:1678-1691` — skips `requireSwiftOperator`, unlike `Array +`, `String +`, and `Data ==`).
- **`Array(...)`, `Dictionary()`, `String(...)`/`Substring(...)`, `Set(dict.keys)`, `dict.keys.contains`, `zip(...).map`'s `.map`** (`expressions-stdlib.swift:438-537, 841-912, 1105`).
- **`Range` / `ClosedRange` properties** (`expressions.swift:613-625`) and **subscripts on `Dictionary`, `String`, `Data`, and `Array[range]`** (`expressions.swift:790-914`; only `Array[Int]` at `919-922` verifies `Swift` USR `s:SayxSicip`).

### 3.2 `swiftChecked` vs. `mathematical` Precondition Misalignments
- **Unconditional vs. checked length bounds:** `.textConcat` (`transform.swift:529-530`) and `.textAppendChar` (`465-466`) assert `<= Int64Max` unconditionally (even in `mathematical`, matching `SwiftText`), whereas `.arrayConcat`, `.arrayRepeating`, `.arrayInsertAt`, `.setUnion`, `.dictionaryUpdateKey`, and `.data*` upper bounds are gated by `context.checked` (`467-524`).
- **Explicit `assert` vs. implicit helper `requires`:** `.fixedConvert` emits an explicit `assert` in `emitBuiltinPreconditions` (`transform.swift:485-490`), whereas `.uint8Convert`, `.intConvert`, `.optionalValue`, signed `<<`, `.setInsert`, and `.dictionaryUpdate` omit explicit `assert`s and rely on Dafny helper preconditions or subset-type obligations (`AsUInt8`, `BitShlInt`, `SwiftSet`, `SwiftMap`).
- **`.fixedAddOverflow` / `.fixedSubOverflow` (`dafny.swift:634-641, 842-845`):** Always wrap `.int` at 64-bit `Int64` bounds even in `mathematical` mode.
- **`.dataAppendByte` vs. `.dataInsertByte` (`dafny.swift:682-684`):** `.dataInsertByte` emits `[(\(a[1]) as SwiftUInt8)]` (needed when `a[1]` was lowered as a checked `var tmp: int` with `assert 0 <= tmp <= 255`), while `.dataAppendByte` omits the cast and can hit the same `seq<int>` widening on checked literals.

### 3.3 Support Prelude Bloat & `dafnyKeywords` Drift
- **Unconditional emission (`dafny-support.swift:199-285, 482-485, 554, 561, 819-838`):** Even a 1-line integer function receives `JSTruncDiv`, `JSRem`, `DropFirst`, `PrefixSeq`, `SuffixSeq`, `Perm`, `SeqFilter`, `SeqFirst`, `SeqFirstIndexFrom`, `SeqFirstIndex`, `Option`, `SwiftResult`, `MapAddUnique`, `SwiftText`, `ConcatString`, `TextSequenceContains`, `SwiftUInt8`, `AsUInt8` (~20 baseline proof obligations per module).
- **`dafnyKeywords` (`dafny.swift:282-313`):** Missing emitted globals **`SeqFirstIndexFrom`** and **`MapKeysUnionBound`**, while retaining ~30 deleted legacy symbols (`UTF8ScalarLength`, `NFC`, `Flatten`, `GraphemeCount`, `Clusters`, `IntToString`, `BoolToString`, `SeqMap`, etc.).

### 3.4 Zero-Hidden-Axioms Policy & Deferred Broad Models (`wip/keepassium-broad-models`)
- **Current invariant (strictly upheld on `main`):** `__LemmaSwiftSupport.dfy` contains **zero `{:axiom}` declarations** and **zero bodyless builtin functions**. Every builtin helper has a constructive, Dafny-verified definition, so `dafny audit` reports **0 findings** for any pure verified module that doesn't use `//@ extern`, `//@ assume`, or `//@ assume_final`.
- **Why `Data` Base64 decoding was deferred off `main`:** `Foundation.Data(base64Encoded:)` on Apple platforms has subtle non-RFC-4648 quirks (whitespace/padding tolerance), so the draft on `wip/keepassium-broad-models` emitted `function {:extern} {:axiom} Base64DecodeString` directly into `__LemmaSwiftSupport.dfy` — even for encoding-only programs! That violated both the zero-hidden-axioms invariant and `auditStagedModule` reconciliation (`workspace.swift:791-795`).
- **Why `StringRepeat` / `StringReplaceAll` were deferred:** They had an `EN-23` `mathematical`-mode precondition mismatch (helper `requires <= Int64Max` unconditionally while `transform.swift` asserted only under `context.checked`), and `StringReplaceAll`'s recursive opaque definition exceeded 15s verification timeouts.

---

## 4. Design Alternatives for `EN-18`

### Alternative 1: Declarative Builtin Specification Table (`BuiltinDescriptor`) — Recommended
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

### Alternative 2: Strongly-Typed Per-Category IR Enums (Replace `BuiltinOp` + `[VerificationExpression]`)
Replace `.builtin(BuiltinOp, [VerificationExpression], VerificationType)` with domain-specific typed IR enums (`.dataOp(DataOp)`, `.textOp(TextOp)`, `.intOp(IntOp)`, `.collectionOp(CollectionOp)`), where each enum case has named fields (`case insertByte(receiver: ..., byte: ..., index: ...)`).

- **Pros:** Eliminates positional `[VerificationExpression]` arrays and arity checks completely; Swift pattern matching prevents operand swaps.
- **Cons:** Large churn across `ir.swift`, `forEachChild`, `transform.swift`, `dafny.swift`, and `dafny-support.swift` (123 cases touching every AST visitor), and still does not by itself force `moduleName` checks, `closureSafe`, or `DafnySupportNeeds` without also having a descriptor table.
- **Verdict:** Works best as a **companion** to Alternative 1 (typed smart-constructor helpers like `VerificationExpression.dataInsertByte(receiver:byte:index:)` over `.builtin`, without blowing up `VerificationExpression`'s enum size).

### Alternative 3: Policy for Non-Constructive / Axiomatized Stdlib Models (Base64 Decode, Crypto, Regex)
When a Foundation/stdlib API cannot be given a constructive, bit-exact Dafny definition (e.g. `Data(base64Encoded:)` with Apple's padding quirks):
- **Option 3A (Strict zero-hidden-axioms — Recommended):** Never emit `{:axiom}` in `__LemmaSwiftSupport.dfy`. Model only constructive operations as builtins (e.g. RFC 4648 `Data.base64EncodedString()` *can* be constructive and on-demand), and require users who need `Data(base64Encoded:)` to declare an explicit `//@ extern` wrapper (which `dafny audit` surfaces transparently).
- **Option 3B (Opt-in audited stdlib axioms):** Allow explicitly opted-in stdlib axioms via a `lemmaswift.toml` flag (e.g. `auditedFoundationModels = ["base64Decode"]`), emitting a separate `__LemmaSwiftFoundationAxioms.dfy` authorized in `auditStagedModule` and visibly reported by `dafny audit`.
- **Option 3C (Hidden axioms in `__LemmaSwiftSupport.dfy`):** Emit `{:extern} {:axiom}` silently in `__LemmaSwiftSupport.dfy` (what `wip/keepassium-broad-models` did). **Rejected** — silently breaks the zero-hidden-axioms guarantee and contaminates encoding-only modules.

---

## 5. Recommended Rollout Plan

1. **Immediate hygiene (small, zero-risk):**
   - Delete the 5 dead `BuiltinOp` cases (`resultIsSuccess`, `resultValue`, `resultError`, `textDescribeInt`, `textDescribeBool`).
   - Close the `SI-26` residual module-check gaps on `Data` constructors/prefix/dropFirst/properties/mutations/`+` and `Range`/collection constructors/subscripts.
   - Add `SeqFirstIndexFrom` and `MapKeysUnionBound` to `dafnyKeywords` and remove the ~30 dead legacy keyword entries.
   - Add `(byte as SwiftUInt8)` to `.dataAppendByte` (matching `.dataInsertByte`) if needed for Swift 6.3.2 checked literals.
2. **Core `EN-18` implementation:**
   - Add `BuiltinDescriptor` (Alternative 1) starting with `Data`, `runtimeAssert`, and `Text` operations, then extend exhaustively across all `BuiltinOp` cases.
   - Drive `DafnySupportNeeds` and `dafnyKeywords` from the descriptor table and move unconditional prelude helpers (`SeqFilter`, `Perm`, `DropFirst`, etc.) to on-demand emission.
3. **Broad models follow-up (`wip/keepassium-broad-models`):**
   - Follow Option 3A: land constructive `base64EncodedString()` separately (only emitting `Base64EncodeBytes` on demand, zero axioms), keep `Data(base64Encoded:)` as user `//@ extern` (or Option 3B if explicitly opted in), and fix `StringRepeat`/`StringReplaceAll` `mathematical`-mode preconditions and solver performance before merging.

---

## 6. Open Questions

1. For non-constructive Foundation APIs like `Data(base64Encoded:)`, do you prefer **Option 3A** (never put axioms in `__LemmaSwiftSupport.dfy`; use `//@ extern` in user/support Swift) or **Option 3B** (explicit opt-in flag in `lemmaswift.toml`)?
2. Should we migrate unconditional helpers in `__LemmaSwiftSupport.dfy` (`JSTruncDiv`, `DropFirst`, `SeqFilter`, `Perm`, etc.) to on-demand emission via `BuiltinDescriptor`, knowing it reduces per-file Z3 obligations but causes a one-time `.dfy.gen` refresh on case studies?
3. Should `.fixedAddOverflow`/`.fixedSubOverflow` on `Int` remain 64-bit even in `mathematical` mode, or be rejected in `mathematical` mode (since unbounded mathematical `Int` cannot overflow)?
