# Design

LemmaSwift verifies unmodified production Swift value code through `//@` line-comment specifications without modifying executable source, signatures, or imports. Every subsystem in [`tools/src/`](../tools/src/) follows three design principles:

1. **Compiler authority over syntax and static types:** Swift's official parser, typechecker (`swiftc`), in-process `sourcekitdInProc`, and SILGen witness tables own name binding, overload selection, generic substitution, and protocol witness resolution. LemmaSwift never re-implements Swift type inference or falls back to source-spelling heuristics.
2. **Pure algebraic value lowering:** Admitted Swift types, mutations, initializers, control flow, and thrown errors lower to immutable Dafny datatypes, explicit functional state threading, and A-normal-form (ANF) safety assertions—requiring zero heap objects and zero `reads`/`modifies` framing axioms.
3. **Zero hidden axioms:** Built-in support models in `__LemmaSwiftSupport.dfy` are 100% constructive and Dafny-verified. Every unverified assumption (`//@ extern`, `//@ extern opaque`, `//@ assume`, `//@ assume_final`) emits an explicit `{:axiom}` marker that `dafny audit` reconciles 1-to-1 against Swift source directives.

For pipeline stages and file inventory see [ARCHITECTURE.md](ARCHITECTURE.md); for formal proof claims and TCB boundaries see [SEMANTICS.md](SEMANTICS.md); for supported Swift syntax and directives see [SUBSET.md](SUBSET.md) and [ANNOTATIONS.md](ANNOTATIONS.md).

**Contents**

- [Compiler-Backed Frontend and Specifications](#compiler-backed-frontend-and-specifications)
- [Value Semantics and Initializers](#value-semantics-and-initializers)
- [Checked Integers, Bitwise Operations, and Slices](#checked-integers-bitwise-operations-and-slices)
- [Strings and String Indices](#strings-and-string-indices)
- [Equality, Hashing, Collections, and Closures](#equality-hashing-collections-and-closures)
- [Generics and Extensions](#generics-and-extensions)
- [Error Handling](#error-handling)
- [External Boundaries, Opaque Types, and Stub Modules](#external-boundaries-opaque-types-and-stub-modules)
- [Builtin Modeling and Zero Hidden Axioms](#builtin-modeling-and-zero-hidden-axioms)
- [Workspaces, Proof Merging, and Audit Reconciliation](#workspaces-proof-merging-and-audit-reconciliation)

---

## Compiler-Backed Frontend and Specifications

**Implementation:** [`tools/src/Compiler/sourcekit.swift`](../tools/src/Compiler/sourcekit.swift), [`tools/src/Compiler/annotations.swift`](../tools/src/Compiler/annotations.swift), [`tools/src/Compiler/spec.swift`](../tools/src/Compiler/spec.swift), [`tools/src/Compiler/resolve-specs.swift`](../tools/src/Compiler/resolve-specs.swift)

### Toolchain Pairing and Snapshot Integrity

Re-implementing any part of Swift's overload solver, contextual member lookup, `typealias` expansion, or generic substitution risks proving a different symbol or type than Swift actually compiles. LemmaSwift queries the live Swift toolchain under three invariants:

- **`dladdr` toolchain pairing (`SwiftCompiler.executable`):** Locates the loaded `sourcekitd_initialize` symbol at runtime via `dladdr` and invokes `swiftc` from the exact same toolchain directory. Pairing by loaded image path prevents ABI, SDK, and standard-library drift when multiple Xcode or Swift toolchains exist on `PATH` (`SwiftCompiler.validateIntegerTarget` also enforces a 64-bit `-target` whenever `Int` is modeled as 64-bit).
- **UTF-8 snapshot hashing (`CompilerSession`):** SourceKit cursor, index, and expression-type queries use UTF-8 byte offsets. `CompilerSession` hashes every input buffer at session start and re-runs `validateSnapshot()` around compiler queries so concurrent disk edits fail closed instead of binding shifted offsets.
- **Fail-closed resolution:** Missing canonical types or declaration USRs—or compiler-resolved symbols without an explicit verification model—abort translation with a source-located diagnostic.

### Annotation Attachment and Dialect Rewriting

`SourceAnnotations` ([`annotations.swift`](../tools/src/Compiler/annotations.swift)) extracts own-line `//@` comments from token trivia and attaches them by UTF-8 offset to declarations, loops (`//@ invariant` on `while`/`for`; `//@ decreases` on `while` only), statements, and trailing block braces (`}`), rejecting nested local-function declaration directives and any unconsumed orphan directive.

[`spec.swift`](../tools/src/Compiler/spec.swift) parses each specification with `SwiftParser`, folds right-associative `==>` and `<==>` above `FunctionArrowPrecedence` via `SwiftOperators`, rejects mutations, regexes, string interpolation, and general closures (admitting inline closures only on modeled pure collection combinators), and rewrites proof-dialect forms into valid Swift expressions:

- `\result` → result parameter/binding; `\old(e)` → `<prefix>_old(e)`; `\index` → `<prefix>_index`.
- `a ==> b` → `<prefix>_implies(a, b)`; `a <==> b` → `<prefix>_iff(a, b)` (enforcing `Bool` operands and lowering directly to Dafny `==>` and `<==>`).
- `perm(a, b)` → `<prefix>_perm(a, b)`.
- `forall(x: int|nat, body)` / `exists(x: int|nat, body)` → `<prefix>_(forall|exists)_(int|nat)({ (x: Swift.Int) -> Swift.Bool in return body })`.

### Shadow Helper Synthesis, Combined Body Cloning, and Ghost Remapping

Rather than maintaining a separate typechecker for comments, `SpecificationSource` ([`resolve-specs.swift`](../tools/src/Compiler/resolve-specs.swift)) synthesizes temporary `__lemma_*` Swift helper functions inside a shadow copy of the source file and typechecks them with `swiftc` and SourceKit:

```swift
// Authored Swift:
//@ verify
//@ ensures \result > x
func step(_ x: Int) -> Int {
  //@ ghost let start = x
  let y = x + 1
  //@ assert y > start
  return y
}

// Synthesized in SpecificationSource (conceptual):
func __lemma_ens_0(_ x: Int, __lemma_result: Int) -> Swift.Bool { return __lemma_result > x }
func __lemma_body_0(_ x: Int) -> Int {
  let start = x
  let y = x + 1
  let __lemma_chk_0: Swift.Bool = y > start; _ = __lemma_chk_0
  return y
}
```

- **Exact lexical and generic context:** Helpers sit inside the enclosing nominal, extension, and generic `where` scope. To let appended extension helpers reference `private` nested owners without shifting byte offsets, `exposePrivateNestedOwners` overwrites the 7 UTF-8 bytes of `private` in-place with 7 spaces; `NestedTypeScopeTable` qualifies ancestor-sibling nested types.
- **Declaration contract helpers:** `requires`, `ensures`, and declaration `decreases` emit pure helper functions taking the declaration's parameters (typing `\result` as `T`, `T?` on `init?`, `Result<T, E>` on `throws(E)`, or `Result<T, any Error>` on untyped `throws`).
- **Combined body cloning (`cloneCombinedBody`):** Each declaration body is cloned **once** via reverse-ordered UTF-8 byte edits (`EditedSource`), injecting all `//@ ghost` declarations and typed check bindings at their exact lexical offsets (`ProofSites`) in a single compiler pass.
- **Offset-keyed USR remapping (`ProofContext`):** `LocalSyntaxCollector` walks original declarations (including nested local function parameters and bodies), maps original byte offsets through `EditedSource.translatedOffset(_:)`, and aliases cloned SourceKit USRs back to original parameter/local USRs. Ghost variables are keyed by declaration byte offset (`"ghost#\(owner)#\(ghost.offset)"`), preventing name collisions when disjoint `if`/`else` or `switch` arms declare same-named ghosts.

---

## Value Semantics and Initializers

**Implementation:** [`tools/src/Frontend/nominals.swift`](../tools/src/Frontend/nominals.swift), [`tools/src/Frontend/types.swift`](../tools/src/Frontend/types.swift), [`tools/src/Frontend/resolve.swift`](../tools/src/Frontend/resolve.swift), [`tools/src/Frontend/expressions.swift`](../tools/src/Frontend/expressions.swift), [`tools/src/Frontend/statements.swift`](../tools/src/Frontend/statements.swift), [`tools/src/Frontend/statements-switch.swift`](../tools/src/Frontend/statements-switch.swift), [`tools/src/Core/transform.swift`](../tools/src/Core/transform.swift)

### Pure Algebraic Nominals and Copy-In/Copy-Out Mutation

`NominalCatalog` indexes local `struct`, `enum`, `extension`, and `typealias` declarations by compiler USR across all module sessions (flattening active `#if` blocks and resolving extensions through `typealias`es). `NominalModels` lowers reachable value types on demand to algebraic Dafny `datatype`s:

- **Structs and enums:** A `struct` lowers to a single-constructor `datatype` (`Make<Name>`) over compiler-ordered stored fields (`static let` constants inline their compiler-checked expressions; `willSet`/`didSet`, `lazy`, and property wrappers fail closed). An `enum` lowers to one constructor per case, including generic and `indirect` recursive datatypes checked for inhabitation by Dafny with zero axioms.
- **Copy-in/copy-out `mutating` methods and `\old(...)`:** Because Swift value types cannot alias on the heap, `mutating` methods take an immutable entry receiver and return the updated value alongside any result (`(self: Self, res: R)`, `(self: Self)` for `Void`, or `(self: Self, res: SwiftResult<R, E>)` when throwing). `\old(expr)` evaluates against the entry receiver. Mutating calls in statements, assignments, and `if`/`guard` boolean or `nil` conditions evaluate arguments left-to-right before updating the receiver variable.
- **Functional path updates and definite-init locals:** Nested mutations (`self.items[i].count += 1`) lower to copy-on-write `pathUpdate` reconstructions with explicit index-bounds checks at each step. Uninitialized locals (`var x: Int`) are tracked in `DafnyLowering.uninitializedLocals` so generated loop validity invariants apply only after initialization.

### Unified Initializer Lowering (`StructInitContext`, `enum`, and `Data`)

Unverified synthesized memberwise initializers (on structs without stored defaults) and 1-to-1 `self.field = param` authored initializers lower directly to `.construct` (preserving left-to-right argument evaluation order via `fieldOrder`).

Verified `init`, `init?`, and `init!` lower to static Dafny factory methods returning `Self` or `Option<Self>` (registering `init!` in `implicitUnwraps`). [`lowerInitializerBody`](../tools/src/Frontend/resolve.swift) handles verified initializers across three paths:

- **Unified `struct` definite-initialization lowering (`StructInitContext`):**
  - Swift guarantees every struct initializer either delegates (`self.init(...)`) on all non-nil paths or initializes stored fields directly on all paths, and `swiftc` proves definite initialization before every field read, whole-`self` use, and return.
  - `SelfInitDetector` classifies delegation up front (skipping nested closures, local functions, and nested types), and LemmaSwift allocates one `#init_field:<field.id>` local per stored field in declaration order.
  - **Non-delegating initializers** evaluate stored-property default expressions **once up front** into `#init_field:*`—preserving Swift's semantics even when a failable `init?` returns `nil` early or overwrites a defaulted field later. **Delegating initializers** leave `#init_field:*` uninitialized so the delegated callee evaluates defaults.
  - The body lowers uniformly through `blockStatements`: `a` and `self.a` read/write `#init_field:*`; `self = expr` and `self.init(...)` unpack fields into `#init_field:*` (returning `None` on failable delegation); and any whole-`self` read (`self`, method/property calls, `return`, end-of-body) constructs `Self` on demand via `ctx.constructedSelf()`:

  ```swift
  // Swift:
  struct Counter {
    var count: Int = 0
    //@ verify
    init?(seed: Int) {
      if seed < 0 { return nil }
      self.count = seed
    }
  }
  ```
  ```dafny
  // Lowered Dafny (conceptual):
  var self_count: SwiftInt := 0;          // stored default evaluated once up front
  if seed < 0 { res := None; return; }
  self_count := seed;
  res := Some(MakeCounter(self_count));   // ctx.constructedSelf()
  ```

- **`enum` initializers:** Declare `receiverID: Self`, assign via `self = .case(...)`, and support delegating `self.init(...)` and `self.init(rawValue:)`.
- **`Foundation.Data` extension initializers:** Declare `receiverID: SwiftData` and support branching `self.init(...)` delegation and post-delegation statements on `init` and `init?`.

### Raw-Value Enums, Single-Evaluation Optionals, and Exhaustive `switch`

- **Raw-value enums:** Enums with `Int`, fixed-width integer (`UInt8`..`UInt64`, `Int32`, `Int64`, `UInt`), or `String` raw types lower `.rawValue` to an exhaustive `match` and `EnumType(rawValue:)` to a single-evaluation chained conditional returning `Option<EnumType>` with zero axioms.
- **Single-evaluation `Optional` matching (`.optionalMatch`):** `Optional<T>` lowers to `datatype Option<+T> = None | Some(value: T)`. Nil-coalescing (`a ?? b`), optional chaining on stored fields and collection `.count`/`.isEmpty`/subscripts (`a?.field`, `a?.count`, `a?[i]`), `if let`, `guard let`, `while let`, and optional `switch` all lower through `.optionalMatch`—evaluating the input once, binding the payload only in the `Some` arm, and evaluating the `None` branch lazily. Forced unwrap (`!`) and compiler-selected implicitly unwrapped optional (`T!`) uses emit explicit `.Some?` assertions.
- **Exhaustive `switch`, pattern matching, and traps ([`statements-switch.swift`](../tools/src/Frontend/statements-switch.swift)):** Supports `switch` statements and expressions over enums/`Optional`/`Result` (grouped cases, `let`/`var` bindings, single-level nested patterns on single-payload cases), tuples (`switch (a, b)` evaluated once left-to-right), scalars/ranges (`..<`, `...`, one-sided ranges), and structural `Equatable` or `opaque(equatable)` types (rejecting custom `~=`), plus `if case`/`guard case`, unconditional `fallthrough` into non-binding cases, unlabeled tail `break`, inlined non-capturing non-recursive local `func` helpers, and runtime trap assertions (`assert`/`precondition` → `assert cond;`, `fatalError`/`preconditionFailure`/`assertionFailure` → `assert false;`).

---

## Checked Integers, Bitwise Operations, and Slices

**Implementation:** [`tools/src/Core/ir.swift`](../tools/src/Core/ir.swift), [`tools/src/Core/transform.swift`](../tools/src/Core/transform.swift), [`tools/src/Core/dafny.swift`](../tools/src/Core/dafny.swift), [`tools/src/Core/dafny-support.swift`](../tools/src/Core/dafny-support.swift)

### `swiftChecked` vs. `mathematical` Integer Modes and Fixed-Width Types

Specifications always use mathematical integer arithmetic, while executable code follows the module's `integerModel` (see [SEMANTICS.md](SEMANTICS.md#verification-modes-and-value-domains) and [SUBSET.md](SUBSET.md#integer-model)):

- **`swiftChecked` (64-bit default):** Models `Int` as `SwiftInt` (`[-2^63, 2^63 - 1]`) and bounds collection lengths (`SwiftArray`, `SwiftSet`, `SwiftMap`, `SwiftData`) by `Int64.max`. Boundary-only subset types would unsoundly accept `(Int.max + 1) - 1`; instead, [`DafnyLowering`](../tools/src/Core/transform.swift) lowers every executable subexpression (including short-circuit `&&`/`||`, `switch` expressions, and loop conditions) into ANF temporaries with explicit intermediate overflow, division-by-zero, and `Int.min / -1` assertions in left-to-right evaluation order.
- **`mathematical`:** Models `Int` as unbounded Dafny `int` with unbounded collection lengths, while retaining division-by-zero, subscript/slice bounds, and fixed-width integer range checks.
- **Fixed-width integers, ranges, and `random(in:)`:** `UInt8` (`SwiftUInt8`) and on-demand `UInt16`, `UInt32`, `UInt64`, `Int32`, `Int64`, and 64-bit `UInt` (`FixedIntKind`) enforce exact bit-width bounds in both modes. Division and remainder truncate toward zero (`JSTruncDiv` / `JSRem`) to match Swift, and conversions (`T(_:)`, `T(exactly:)`, two's-complement `T(bitPattern:)`, modular `T(truncatingIfNeeded:)`), overflow-reporting arithmetic, `.bigEndian` byte swaps, `Range`/`ClosedRange` (`lowerBound <= upperBound`), and nondeterministic `T.random(in:)` (`:|`) all lower without axioms.

### Zero-Axiom Pure-Arithmetic Bitwise and Shift Model

Bridging Dafny `int` to fixed-width `bvN` bitvectors triggers SMT bit-blasting timeouts on multi-byte shift-and-mask codecs. [`dafny-support.swift`](../tools/src/Core/dafny-support.swift) instead emits constructive, zero-axiom recursive arithmetic functions on demand (`Pow2`, `BitAndNat`, `BitOrBounded`, `BitXorBounded`, `BitShrNat`, width-specialized `Bit*8..64`, and signed `Bit*Int`) with proved algebraic postconditions for common byte masks and shifts:

- **Unsigned types (`UInt8`..`UInt64`, `UInt`):** Shifts assert `0 <= shift < bitWidth` (left shift `(a * Pow2(s)) % 2^w`; right shift `BitShrNat(a, s)`), and `~x` lowers to `max - x`.
- **Signed `Int`, `Int64`, and `Int32`:** Lower `&`, `|`, `^`, `<<`, `>>` through `Bit*Int` and `~x` to `-x - 1`, followed by `checkedInteger` target range assertions (`[-2^31, 2^31 - 1]` for `Int32`; `[-2^63, 2^63 - 1]` for `Int` and `Int64` under checked bounds). `BitOrInt` and `BitXorInt` assert non-negative operands (`0 <= a, b <= Int64.max`); `BitAndInt` asserts 64-bit bounds with at least one non-negative operand (`a >= 0 || b >= 0`, handling negative masks via `a - BitAndNat(a, -b - 1)`); and shifts assert `0 <= a <= Int64.max` with `0 <= shift < 63` on `Int`/`Int64` and `0 <= shift < 32` on `Int32` (plus `a * Pow2(s) <= Int64.max` on left shift).

### `Foundation.Data` Non-Zero `startIndex` vs. Fail-Closed `ArraySlice<T>`

In Swift, slices share their base collection's indices: `let s = data[2..<5]` has `s.startIndex == 2`, and `s[0]` traps. LemmaSwift models `Data` and `ArraySlice<T>` with complementary soundness guarantees:

- **`Foundation.Data` (`MakeSwiftData(bytes: seq<SwiftUInt8>, startIndex: int)`):**
  - Enforces `0 <= startIndex` in both integer modes (plus `|bytes| <= Int64.max && startIndex + |bytes| <= Int64.max` in `swiftChecked`), propagated recursively by `DafnyContext.validity` across containers, optionals, `Result`, tuples, structs, enums, and loop invariants.
  - Fresh constructors (`Data()`, `Data(count:)`, `Data(bytes)`, `[UInt8] + Data`) set `startIndex == 0`; prefix/growth operations (`d[..<hi]`, `d + other`, `append`, `insert(_:at:)`, `prefix`) preserve `d.startIndex`; lower-bounded slices and drops (`d[lo..<hi]`, `d[lo...hi]`, `d[lo...]`, `removeFirst`, `dropFirst`) advance `startIndex`; `d[i]` asserts `d.startIndex <= i < d.startIndex + |d.bytes|` and reads `d.bytes[i - d.startIndex]`; and `d1 == d2` / `starts(with:)` compare `.bytes` only.
- **`ArraySlice<T>` (erased `startIndex`, fail-closed indexing):**
  - Array slicing produces `.arraySlice(T)`, lowered to a Dafny sequence with `startIndex` erased. Value-level operations (`Array(slice)`, `Data(slice)`, `count`, `isEmpty`, `first`, `last`, `+`, `==`, `append(contentsOf:)`, `zip`, and non-indexed closures `map`/`compactMap`/`filter`/`allSatisfy`/`contains(where:)`/`first(where:)`) are admitted, while every index-sensitive operation (`slice[i]`, `startIndex`, `endIndex`, `firstIndex(where:)`, `lastIndex(where:)`) fails closed so `ArraySlice` is never falsely assumed to be 0-indexed.

---

## Strings and String Indices

**Implementation:** [`tools/src/Core/text.swift`](../tools/src/Core/text.swift), [`tools/src/Core/dafny-support.swift`](../tools/src/Core/dafny-support.swift), [`tools/src/Core/transform.swift`](../tools/src/Core/transform.swift), [`tools/src/Core/builtins.swift`](../tools/src/Core/builtins.swift)

### Text Profiles: `opaque` vs. `asciiNoCR`

Dafny 4.11 (`unicode-char = true`) models `string` as a sequence of Unicode scalars (`seq<char>`), whereas Swift `String` is a collection of extended grapheme clusters (`Character`) whose `==` is Unicode canonical equivalence (`"\u{E9}" == "e\u{301}"`, `"\r\n".count == 1`). Each module selects an explicit, versioned `textProfile` (stamped in headers and hashed in `proof-manifest.json`; string interpolation is rejected in all profiles; see [SUBSET.md](SUBSET.md#strings) for the full operation matrix):

| `textProfile` | Identity & Dafny Carrier | Caller Premise | Soundness & Scope Boundary |
| --- | --- | --- | --- |
| `opaque` | `opaque-canonical-unicode-1`<br>`datatype SwiftText = OpaqueText(canonical: string)` | **None** (any valid Unicode `String`) | Compile-time literals are NFC-normalized (`precomposedStringWithCanonicalMapping`) and `.canonical` is never projected. Admits `==`, `!=`, `.isEmpty`, `Set<String>`, `Dictionary<String, V>`, `[String].contains`, and `String` raw-value enums; rejects `.count`, `+`, prefix/suffix checks, `Character`, and indexing. |
| `asciiNoCR` *(default)* | `ascii-no-cr-1`<br>`type SwiftText = s: string \| IsASCIIWithoutCR(s) && \|s\| <= Int64.max` | Every input `String` is 7-bit ASCII without `\r` (`c < 128 && c != 13`) | Eliminates canonical-equivalence collisions and the `\r\n` multi-scalar cluster, making scalar equality, additive `.count` across `+`, `Character` (`SwiftCharacter`), lexicographic `<`/`<=`/`>`/`>=` (`AsciiLexLess` + proved `AsciiLexLessStrictTotalOrder`), `String.Index` slicing, and radix parsing (`Int(str)`, `T(str, radix:)` for `2...36`) exact with zero axioms. |

### Provenance-Checked Function-Local `String.Index` (`SwiftTextIndex`)

In Swift, a `Substring` shares buffer indices with its base `String` (`"xxabc"[idx2...].startIndex` has offset 2 while `String(sub).startIndex` has offset 0), and mutating or reassigning `var s: String` invalidates earlier indices even when the new character content is equal.

Under `asciiNoCR`, `String` and `Substring` both stay `SwiftText` while `String.Index` tracks provenance via a 3-field record:

```dafny
type SwiftTextOrigin = n: int | n >= 1 witness 1
datatype SwiftTextIndex = SwiftTextIndex(source: SwiftText, origin: int, offset: int)
function SwiftTextIndexEq(a: SwiftTextIndex, b: SwiftTextIndex): bool
  requires a.origin > 0 && a.source == b.source && a.origin == b.origin
{
  a == b
}
```

1. **Dynamic monotonic origins (`DafnyLowering`):** Every `String`/`Substring` parameter and local binding receives a distinct positive provenance ID (constant origins when all text bindings are immutable, or a monotonic `textOriginCounter: SwiftTextOrigin` incremented on every local/loop binding and `var` reassignment/mutation; anonymous rvalue strings receive distinct non-positive origins).
2. **Bounds and provenance assertions:** `startIndex` and `endIndex` record `(source, origin)`. Every `index(_:offsetBy:)`, subscript `s[i]`, slice (`s[a..<b]`, `s[..<i]`, `s[i...]`), and `SwiftTextIndexEq` comparison asserts both offset bounds and exact `(source, origin)` match against the receiver's current origin—rejecting `sub[String(sub).startIndex]` and stale post-mutation indices.
3. **Function-local isolation:** `validateVerificationFunctions` ([`builtins.swift`](../tools/src/Core/builtins.swift)) and nominal/collection type gates forbid `String.Index` in function signatures, calls, thrown errors, struct fields, enum payloads, `Set`, and `Dictionary`.

---

## Equality, Hashing, Collections, and Closures

**Implementation:** [`tools/src/Compiler/sourcekit.swift`](../tools/src/Compiler/sourcekit.swift), [`tools/src/Frontend/nominals.swift`](../tools/src/Frontend/nominals.swift), [`tools/src/Frontend/types.swift`](../tools/src/Frontend/types.swift), [`tools/src/Frontend/expressions.swift`](../tools/src/Frontend/expressions.swift), [`tools/src/Frontend/expressions-stdlib.swift`](../tools/src/Frontend/expressions-stdlib.swift), [`tools/src/Frontend/statements.swift`](../tools/src/Frontend/statements.swift), [`tools/src/Core/dafny.swift`](../tools/src/Core/dafny.swift), [`tools/src/Core/dafny-support.swift`](../tools/src/Core/dafny-support.swift)

### Whole-Module SILGen Witness-Table Verification

Lowering Swift `==`, `Set<T>`, and `Dictionary<K, V>` to Dafny structural equality is sound **if and only if** Swift dispatches `Equatable` and `Hashable` to structural witnesses. SourceKit call-site `cursorinfo` alone cannot detect protocol-extension overrides (such as `extension Equatable where Self: Identifiable` locally or in an imported `.swiftmodule`), because SourceKit still reports `Swift.Equatable.==` at `a == b`.

LemmaSwift enforces structural conformance via a lazy, whole-module **SILGen witness-table oracle** (`WitnessTableEvidence` in [`sourcekit.swift`](../tools/src/Compiler/sourcekit.swift), `explicitWitnessDeclarations` in [`nominals.swift`](../tools/src/Frontend/nominals.swift), and `verifyStructuralWitness` / `verifyComparableDefaultWitnesses` in [`types.swift`](../tools/src/Frontend/types.swift)):

- **Cached whole-module SILGen:** When `supportsEquality` or `supportsHashability` is queried on a local nominal, LemmaSwift runs `swiftc -emit-silgen -whole-module-optimization` once on unmodified module sources in an isolated temporary directory and parses all `sil_witness_table` thunks and callee `function_ref` lists.
- **Structural `Equatable` gate:** Requires (1) zero handwritten `==`, `__derived_struct_equals`, or `__derived_enum_equals` declarations across all `compilationSources`; (2) `#Equatable."=="` dispatching either to compiler-synthesized `__derived_struct_equals`/`__derived_enum_equals` (whose SIL body calls only `vettedStdlibEqualsRefs`, verified local nominal `__derived_*_equals` callees, or `opaque(equatable)` `==` witnesses) **or** to exact stdlib `RawRepresentable.==` with a pure, non-overridden `rawValue` getter; and (3) recursive `supportsEquality` on all stored fields or enum payloads.
- **Structural `Hashable` gate:** Additionally requires zero handwritten `hash(into:)`, `hashValue`, or `_rawHashValue(seed:)` declarations, `Hashable` witness thunks dispatching strictly to synthesized witnesses (calling only `vettedStdlibHashRefs`) or exact stdlib `RawRepresentable` thunks, and recursive `supportsHashability` on all components. Benign marker protocols (`Codable`, `Sendable`, app-local markers) pass automatically when SILGen confirms structural synthesis.
- **Derived `Comparable` and `min`/`max`:** Types with a verified `static func <` (plus custom `-`, `+`, `^` operators) admit derived `<=`, `>`, `>=` and `Swift.min`/`Swift.max` only when `verifyComparableDefaultWitnesses` confirms in SILGen that `<` dispatches to the verified USR and `<=`, `>=`, `>` use exact Swift stdlib default thunks, lowering via left-to-right single-evaluation `.letIn` bindings matching Swift's tie-breaking with zero axioms.

### `Set<T>` and `Dictionary<K, V>`

`Set<T>` and `Dictionary<K, V>` lower to `SwiftSet<T>` / `SwiftMap<K, V>` in `swiftChecked` mode (`set<T>` / `map<K, V>` in `mathematical` mode), omitting hash values and iteration order because Swift's `Hasher` is randomly seeded per process (see [SUBSET.md](SUBSET.md#types) for supported operations):

- **Constructive helpers:** `Set(seq)` and `formUnion` lower via zero-axiom `SeqToSet`; non-distinct executable dictionary literals enforce Swift's runtime duplicate-key trap via `MapAddUnique`.
- **Balanced `MapFromSeq` for large distinct literals:** Deeply nested `map[k1 := v1, ...]` terms slow Z3 on large lookup tables. Distinct constant-key dictionary literals exceeding 16 key/value arguments (> 8 entries; `.dictionaryDistinctLiteral`) chunk entries into 8-pair slices concatenated in a balanced binary tree and pass them to `function {:opaque} MapFromSeq<K, V>`, whose proved quantifiers provide direct key lookup without unfolding.
- **`Foundation.Data` key normalization:** Because `Data.==` ignores `startIndex`, `Data` is excluded from composite and generic structural `Equatable`/`Hashable`. Direct `Set<Data>` and `Dictionary<Data, V>` operations normalize every `Data` key to `MakeSwiftData(d.bytes, 0)` (`DataIndexContract.normalizesDataKey`), paired with the `DafnyContext.validity` invariant `forall dk :: dk in s ==> dk.startIndex == 0` in both integer modes (and `.dataUnknownStartIndex` on values returned by `Set<Data>.insert`/`remove`).

### Inline Collection Closures and `for-in` `\index`

First-class function types and escaping callbacks are rejected; inline collection closures (`{ x in ... }` or `$0`/`$1`) lower in two tiers:

- **Tier 1 — Total expression closures ([`expressions-stdlib.swift`](../tools/src/Frontend/expressions-stdlib.swift), [`transform.swift`](../tools/src/Core/transform.swift)):**
  - `allSatisfy` → `forall`, `contains(where:)` → `exists`, `map` and `zip(a, b).map` → `seq(n, i => ...)`, `Dictionary.merging(_:uniquingKeysWith:)` → map comprehension with `MapKeysUnionBound`, and `filter` / `removeAll(where:)` / `compactMap` / `first(where:)` / `firstIndex(where:)` / `firstIndex(of:)` / `lastIndex(where:)` → zero-axiom recursive helpers `SeqFilter`, `SeqCompact`, `SeqFirst`, `SeqFirstIndex`, and `SeqLastIndex` (shifting `Data` index results by `+ d.startIndex`).
  - `BuiltinDescriptor.closureSafety` and `requireTotalClosureBody` forbid `/`, `%`, indexing/slicing, force-unwrap, dynamic radices, unordered dynamic ranges, `try`, and impure calls. Whenever a closure body has checked arithmetic, shift, or `//@ pure` precondition obligations, `DafnyLowering.lowerClosureExpression` evaluates collection receivers once in ANF and emits a quantified `forall` ghost proof block discharging those assertions across every element.
- **Tier 2 — Loop-desugared closures ([`statements.swift`](../tools/src/Frontend/statements.swift)):** `reduce(_:_:)` (unrolling constant `Range<Int>` up to 16 steps) and `forEach(_:)` desugar to checked Dafny loops supporting multi-statement bodies, local mutations, and early step `return` via labeled blocks.
- **`for` loops and `\index`:** Bounded sequence (`[T]`, `Data`, `asciiNoCR` `String`, `.reversed()`), range (`..<`, `...`, `.reversed()`), `where`-filtered, and `zip(...)` loops snapshot non-variable sequences and expose their zero-based iteration count as `\index` in loop invariants, assertions, assumptions, and ghost statements.

---

## Generics and Extensions

**Implementation:** [`tools/src/Frontend/nominals.swift`](../tools/src/Frontend/nominals.swift), [`tools/src/Frontend/types.swift`](../tools/src/Frontend/types.swift), [`tools/src/Frontend/extract.swift`](../tools/src/Frontend/extract.swift), [`tools/src/Frontend/resolve.swift`](../tools/src/Frontend/resolve.swift), [`tools/src/Core/dafny.swift`](../tools/src/Core/dafny.swift)

- **Type parameters (`T` and `T(==)`) and `where` clauses:**
  - Verified free functions, methods, `struct`s, `enum`s, and specialized generic `typealias`es support type parameters `<T, ...>` (including `Void` arguments such as `Box<Void>`), using `swiftc` and SourceKit for call-site overload resolution and concrete type substitution.
  - Unconstrained parameters lower to Dafny `T`. Constraints `T: Equatable` and `T: Hashable` (in parameter lists or `where` clauses) resolve via SourceKit (`resolvedSwiftEqualityConstraint`) to exact `Swift.Equatable` (`s:SQ`) or `Swift.Hashable` (`s:SH`)—rejecting shadowed local protocols—are tracked separately (`equatableGenerics` vs. `hashableGenerics`), and lower to Dafny `T(==)`.
  - **Why `T(==)` is sound:** Every concrete type instantiation is checked against `supportsEquality` or `supportsHashability`, ensuring Swift's witness is structural and blocking `opaque(equatable)` or unnormalized `Foundation.Data` from satisfying `T: Hashable`.
- **Constrained and external extensions:**
  - Local generic value-type extensions admit `where T: Equatable`, `where T: Hashable`, concrete same-type constraints (`where T == ConcreteType`, substituted via `NominalModels.withSameTypeSubst`), and empty conditional marker conformances (`extension Box: Codable where T: Codable {}`).
  - Extensions on `Foundation.Data`, `Foundation.UUID`, `Swift.String`, and `//@ extern opaque(...)` types may declare verified methods, verified computed properties, `//@ extern` declarations, nested `struct`/`enum` types, and (on `Foundation.Data`) verified `init`/`init?` initializers.
- **Stateless methods on `class` owners and `//@ assume_final`:**
  - Non-generic `class` declarations and extensions may host nested value types, verified `static func`s, and stateless (`self`-free) instance methods without modeling heap references.
  - To prevent subclass overrides from violating contracts at dynamic call sites, stateless class instance methods require either `private` (admitted even on stateful non-generic classes since `self` is unused and overrides cannot exist) or `final` on a fieldless class (no stored or observer properties).
  - On a fieldless non-`final` brownfield class, pairing `//@ assume_final` with `//@ verify` admits the stateless method and emits `lemma {:axiom} <name>_assume_final()` so `dafny audit` surfaces the non-override assumption.

---

## Error Handling

**Implementation:** [`tools/src/Core/ir.swift`](../tools/src/Core/ir.swift), [`tools/src/Compiler/resolve-specs.swift`](../tools/src/Compiler/resolve-specs.swift), [`tools/src/Frontend/expressions.swift`](../tools/src/Frontend/expressions.swift), [`tools/src/Frontend/expressions-stdlib.swift`](../tools/src/Frontend/expressions-stdlib.swift), [`tools/src/Frontend/statements.swift`](../tools/src/Frontend/statements.swift), [`tools/src/Core/transform.swift`](../tools/src/Core/transform.swift), [`tools/src/Core/dafny.swift`](../tools/src/Core/dafny.swift), [`tools/src/Core/dafny-support.swift`](../tools/src/Core/dafny-support.swift)

- **`Result<T, E>` and Swift 6 typed `throws(E)`:**
  - `Swift.Result<T, E>`, `func ... throws(E) -> T`, and throwing computed getters (`get throws(E)`) lower to zero-axiom `datatype SwiftResult<+T, +E> = Ok(value: T) | Err(error: E)` (`SwiftResult<(), E>` for `Void`).
  - `mutating func ... throws(E)` returns `(self: Self, res: SwiftResult<T, E>)`, preserving `self` mutations made prior to throwing along both `Ok` and `Err` paths; `//@ pure` throwing functions CPS-lower `.tryPropagate` steps (`lowerPureExpression`) into pure `function ... by method` declarations.
- **Untyped `throws` via zero-axiom `SwiftAnyError`:**
  - Untyped `func ... throws -> T` (and `get throws`) lowers with `errorType = .anyError` to on-demand `datatype SwiftAnyError = AnyError` (`SwiftResult<T, SwiftAnyError>`).
  - `supportsEquality(.anyError)` and `supportsHashability(.anyError)` are `false` (matching Swift's non-`Equatable` `any Error`), so erasing thrown error payloads to `AnyError` can never prove false equalities between distinct errors and adds zero `{:axiom}` findings.
- **Contracts, `throw`, `try` / `try?`, widening, and `do`/`catch`:**
  - `SpecificationSource` types `\result` as `Swift.Result<T, E>` or `Swift.Result<T, any Swift.Error>`, letting `swiftc` typecheck `switch \result { case .success(let v): ... case .failure: ... }` postconditions.
  - `throw expr` evaluates and checks `expr` for runtime traps (supporting modeled errors, `catch let e` rethrows, and audited `//@ extern` error initializers/factories) before returning `Err(e)` or `Err(AnyError)`.
  - `try call(...)` and `try result.get()` propagate matching typed errors and automatically widen typed `Err(e: E)` to `Err(AnyError)` inside untyped `throws` scopes (`resolvePropagatedErrorType`); `try? expr` maps `Ok`/`Err` to `Option<T>` with Swift optional flattening.
  - `do` / `do throws(E)` / `catch` lowers via labeled blocks and `catchStack`, supporting catch-all `catch` / `catch let e` handlers on typed and untyped `do`, plus enum-case `catch` patterns with automatic rethrow of uncovered cases on typed `do` (downcast/pattern catches on untyped `do`, `try!`, throwing initializers, and `rethrows` fail closed).

---

## External Boundaries, Opaque Types, and Stub Modules

**Implementation:** [`tools/src/CLI/config.swift`](../tools/src/CLI/config.swift), [`tools/src/Compiler/sourcekit.swift`](../tools/src/Compiler/sourcekit.swift), [`tools/src/Frontend/extract.swift`](../tools/src/Frontend/extract.swift), [`tools/src/Frontend/types.swift`](../tools/src/Frontend/types.swift), [`tools/src/Frontend/resolve.swift`](../tools/src/Frontend/resolve.swift), [`tools/src/Frontend/expressions-stdlib.swift`](../tools/src/Frontend/expressions-stdlib.swift), [`tools/src/Core/dafny.swift`](../tools/src/Core/dafny.swift), [`tools/src/Core/dafny-support.swift`](../tools/src/Core/dafny-support.swift)

### Built-In `Foundation.UUID` and Audited `//@ extern opaque` Types

- **Built-in `Foundation.UUID` (`SwiftUUID`):** Emitted on demand as `type SwiftUUID(==, !new)` in `__LemmaSwiftSupport.dfy` with **zero `{:axiom}` findings**, modeling Foundation's immutable 128-bit value semantics and total structural `Equatable`/`Hashable`.
- **Audited `//@ extern opaque` types:** Non-generic external or unmodeled types manipulated abstractly by verified code are annotated on an empty `extension T {}` (no inheritance clause, `where` clause, or body) or directly on a non-generic nominal declaration (outside functions, protocols, and `#if` blocks):
  - `//@ extern opaque` → `type {:axiom} T(!new)` (passing and nominal/collection storage; no `==` or hashing).
  - `//@ extern opaque(equatable)` → `type {:axiom} T(==, !new)` (adds `==`/`!=` and structural `Equatable` containment).
  - `//@ extern opaque(hashable)` → `type {:axiom} T(==, !new)` (adds `Set<T>`, `Dictionary<T, V>` keys, and structural `Hashable` containment).
- **Conformance probes and zero structural leakage:** `opaqueProbeDeclarations` synthesizes compile-time `__reqEq<E: Swift.Equatable>` / `__reqHash<H: Swift.Hashable>` checks verified by `swiftc -typecheck`. Stored fields, initializers, and `mutating` calls remain hidden even if source definitions exist in `compilationSources` or stubs, and `!new` declares heap-independence without assuming `(0)` inhabitance while surfacing 1-for-1 in `dafny audit`.

### Audited `//@ extern` Callables and the Ignored-Argument Allowlist

`//@ extern` marks trusted non-`mutating` functions/methods, computed properties, stored `static let`/`static var` constants (lowered as 0-arg callables; standard C SI time macros `NSEC_PER_*` and `USEC_PER_SEC` are modeled directly by ClangImporter USR without axioms), and non-failable `init` declarations on `Swift.Error`-conforming types (verified by a `swiftc` `Error` probe and returning `SwiftAnyError`).

- **Dafny emission:** `//@ extern` + `//@ pure` emits `function {:axiom}` (requiring every parameter to be modeled and forbidding `-> Never`); impure `//@ extern` emits `method {:axiom}` (with `ensures false` on `-> Never` crash helpers), preserving authored contracts for `dafny audit`.
- **Modeled defaults vs. ignored diagnostic parameters:** Modeled parameters with default values stay in the Dafny signature and lower their default expressions when omitted. On impure `//@ extern` declarations, diagnostic parameters (source-location macro defaults `#file`/`#fileID`/`#filePath`/`#function`/`#line`/`#column`, attributed parameters such as `@autoclosure () -> String`, unnamed `_` or unmodeled parameter types, and `String` arguments on contractless `//@ extern` error initializers) are omitted from the Dafny signature (`isModeled = false`).
- **Compiler-checked call-site safety allowlists:** Because Swift evaluates call-site arguments before entering the `//@ extern` callee, omitted defaults and skipped arguments must pass strict compiler-checked allowlists so they can never hide a runtime trap or mutation:
  - *Omitted defaults (`isSafeOmittedExternDefault`):* Restricted to source-location macros on stdlib string/integer types, plain non-interpolated literals on built-in stdlib scalar/string types, `nil` on `Swift.Optional`, or empty `[]`/`[:]` on stdlib collections (rejecting custom `ExpressibleBy*Literal` types and trapping expressions).
  - *Supplied ignored arguments (`validateIgnoredExternArgument` / `isSafeInterpolatedExpression`):* Restricted to plain literals, source-location macros, non-IUO local/parameter/enum-case bindings, compiler-verified **stored** fields of modeled structs, tuples/arrays of allowlisted terms, and string interpolations over allowlisted stdlib primitives (`Bool`, integers, `String`, `Character`) or types with verified-total `description`/`debugDescription` getters (rejecting arbitrary computed properties, custom operators, IUO unwraps, and `TextOutputStreamable`).

### `compilationSources` and `stubModules` Isolation

- **`compilationSources`:** Typechecked alongside `sources` so unverified same-module files can supply nominal types, memberwise initializers, and `static let` constants, while `//@ verify` and `//@ extern` declarations are extracted exclusively from `sources`.
- **`stubModules`:** Entries `"ModuleName:relative/path/Stub.swift"` in `lemmaswift.toml` compile minimal `.swiftmodule` shims into an ephemeral `-I` directory via `swiftc -emit-module -parse-as-library` for unreached external `import`s, pinning SHA-256 stub hashes in `proof-manifest.json`.
- **Three fail-closed isolation rules:**
  1. Verified declarations, contracts, and modeled nominals may never reference any symbol or type from a stubbed module unless explicitly declared `//@ extern opaque(...)`.
  2. Verified declarations may never call unverified functions, computed properties, or custom initializers defined in `compilationSources`.
  3. Stub modules may never extend any modeled Swift stdlib or Foundation type or protocol—enforced both syntactically before compilation and semantically via a `CompilerSession` USR/`typeUSR` pass over compiled stubs to block `typealias` and cross-stub alias bypasses.

---

## Builtin Modeling and Zero Hidden Axioms

**Implementation:** [`tools/src/Core/builtins.swift`](../tools/src/Core/builtins.swift), [`tools/src/Core/ir.swift`](../tools/src/Core/ir.swift), [`tools/src/Core/dafny-support.swift`](../tools/src/Core/dafny-support.swift), [`tools/src/Core/dafny.swift`](../tools/src/Core/dafny.swift)

### Exhaustive `BuiltinDescriptor` Table (121 `BuiltinOp`s)

Every modeled primitive, numeric, range, `Foundation.Data`, collection, `Optional`, `Result`, and text operation lowers to a closed `enum BuiltinOp` with **121 active cases** (4 core/meta, 4 `Optional`, 2 `Result`, 13 integer/fixed-width, 7 range, 26 `Foundation.Data`, 16 array/sequence, 11 `Set`, 7 `Dictionary`, and 31 character/text). Frontend recognition verifies SourceKit `moduleName` (`Swift` or `Foundation`) on constructors, members, subscripts, and operators so local declarations or extensions cannot spoof built-in operations.

In [`Core/builtins.swift`](../tools/src/Core/builtins.swift), an exhaustive `switch` (`BuiltinOp.descriptor`) requires every `BuiltinOp` to declare six compile-time contracts:

1. **`arity`:** Exact operand count (`nil` only for variadic tuple, set, and dictionary literals).
2. **`evaluation` (`BuiltinEvaluationPolicy`):** `.eagerAll` (left-to-right ANF), `.nondeterministic` (`random(in:)` and `Set<Data>` member `startIndex` abstraction; forbidden in specs, closures, and `//@ pure` bodies), or `.specificationOnly` (`\old`, `perm`; forbidden in executable code).
3. **`dataIndex` (`DataIndexContract`):** Classifies `Data` and collection-key behavior (`.constructsZeroOrigin`, `.preservesReceiverStartIndex`, `.shiftsReceiverStartIndex`, `.readsRelativeToStartIndex`, `.readsBytesOnly`, `.normalizesDataKey`).
4. **`closureSafety` (`BuiltinClosureSafety`):** Governs Tier 1 collection-closure totality (`.total`, `.requiresConstantRadix`, `.requiresOrderedConstantRange`, or `.forbidden`).
5. **`textProfile` (`BuiltinTextProfileRequirement`):** `.none`, `.opaqueAndAscii`, or `.asciiNoCROnly`.
6. **`support` (`Set<BuiltinSupportFeature>`):** Drives on-demand helper emission in `DafnySupportNeeds`.

### `executablePreconditions`, `validateVerificationFunctions`, and Zero-Axiom Support

- **`executablePreconditions`:** `DafnyLowering` queries `BuiltinOp.executablePreconditions` (exhaustive over all 121 `BuiltinOp`s) to emit runtime trap assertions uniformly in method bodies and quantified closure safety blocks across `swiftChecked` and `mathematical` modes.
- **`validateVerificationFunctions`:** Validates Core IR invariants prior to Dafny emission: descriptor arity, text-profile admissibility, `.specificationOnly`/`.nondeterministic` placement, `.construct` `fieldOrder` permutations, `throw`/`try` scoping, lexical closure of synthetic `#...` binders, and function-local `String.Index` isolation.
- **On-demand `__LemmaSwiftSupport.dfy` with strictly zero axioms:** `DafnySupportNeeds.collect` emits only the support types and helpers referenced by the module's IR, while `DafnyNameAllocator` deterministically maps Swift USRs to collision-free Dafny identifiers. `__LemmaSwiftSupport.dfy` contains **zero `{:axiom}` attributes and zero bodyless functions**—only user-declared `//@ extern opaque(...)` types emit `type {:axiom}`, so pure verified modules always report `0` `dafny audit` findings.

---

## Workspaces, Proof Merging, and Audit Reconciliation

**Implementation:** [`tools/src/CLI/config.swift`](../tools/src/CLI/config.swift), [`tools/src/Core/dafny.swift`](../tools/src/Core/dafny.swift), [`tools/src/Trust/proof_additions.swift`](../tools/src/Trust/proof_additions.swift), [`tools/src/Trust/workspace.swift`](../tools/src/Trust/workspace.swift)

### Transparent `//@ pure` vs. `//@ pure` + `//@ opaque`

Declarations marked `//@ pure` lower to Dafny `function ... by method { ... }` definitions (proving that the executable ANF `by method` body equals the logical `function` body; see [ANNOTATIONS.md](ANNOTATIONS.md#pure-functions-and-proof-patterns)):

- **Transparent `//@ pure` (`_ensures` companion lemma):** When `derivedLogicalBody` lowers a loop-free body into a closed-form Dafny expression (propagating real `TranslationError`s directly), `function f(...)` stays transparent for automatic Z3 unfolding and authored postconditions are emitted on a companion `lemma f_ensures(...) {}` where inductive proofs can be authored in `.dfy`.
- **Imperative `//@ pure` (`_pure` slot):** When a `//@ pure` body contains loops or `do`/`catch` with no automatic closed-form expression, LemmaSwift emits `function f(...) { f_pure(...) } by method { ... }` plus a bodyless `function f_pure(...)` slot to be defined in `.dfy` (flagged by `dafny audit` if left bodyless).
- **Opaque pure (`//@ pure` + `//@ opaque`):** Emits `function {:opaque} f(...)` with `ensures` attached directly on `f`'s header and `reveal f();` at the start of `by method`, giving callers `f`'s postconditions without unfolding large or recursive bodies.

### Additions-Only `ProofMerge` and Static `ProofAdditions` Gate

Each `[[modules]]` entry in `lemmaswift.toml` (supporting shared `sourceRoot`s across disjoint `sources` lists and `proofRoot`s outside Xcode target directories) manages read-only `<File>.dfy.gen` baselines, additions-only `<File>.dfy` files, immutable `__LemmaSwiftSupport.dfy`, optional standalone `proofFiles`, and `dfyconfig.toml` (`allow-warnings = false`, `unicode-char = true`).

`ProofMerge` re-anchors authored `.dfy` proof additions onto regenerated `.dfy.gen` baselines via `CollectionDifference`, unique surrounding line anchors, declaration keys, `emptyBody` (`*_ensures`), and `bodylessSlotAnchor` (`*_pure`), failing closed on altered baseline lines or ambiguous anchors. `ProofAdditions.validate` ([`proof_additions.swift`](../tools/src/Trust/proof_additions.swift)) then checks every merged `.dfy` and standalone `proofFiles` entry:

- **Line & token identity:** Splits strictly on `\n` (rejecting `\r`, U+2028, and U+2029 in added lines to prevent early `//` comment termination), verifies ordered baseline subsequence preservation, and checks per-line Dafny token identity so unclosed `/*` comments or `@"..."` strings cannot alter generated lines.
- **Bypass & structural checks:** Rejects added trust/bypass tokens (`assume`, `expect`, `decreases *`, `include`, `{:axiom}`, `@Axiom`, `{:only}`, `@VerifyOnly`, `{:extern}`, non-`true` `{:verify}`/`{:termination}`, or duplicated generated axiom lines), bodyless authored callables, added `requires` on generated headers, unbalanced or statement-wrapping blocks, early `return`/`break`/`continue`, bare `:=`/`:|` assignments, and block-level `var`/`const` shadowing in generated method bodies. Authored `.dfy` diffs should also be reviewed against `.dfy.gen` in code review ([SEMANTICS.md](SEMANTICS.md#proof-integrity-and-audit-gate)).

### Staged Verification, 1-to-1 `dafny audit` Reconciliation, and Manifest Freshness

1. **Snapshot planning (`planWorkspace`):** Reads raw-byte snapshots of `lemmaswift.toml`, Swift `sources`, `compilationSources`, `stubModules`, `proofFiles`, and existing outputs, enforces `proofRoot` symlink containment and `__LemmaSwiftSupport.dfy` immutability, and merges in memory.
2. **Staged `dafny verify` (`verifyStagedModule`):** Writes artifacts to an isolated temporary directory (parallelized across modules via `LEMMASWIFT_JOBS`) and runs `dafny verify --verification-time-limit <T> dfyconfig.toml`, mapping any failures back to `proofRoot` paths and enclosing Swift function names.
3. **1-to-1 `dafny audit` reconciliation (`auditStagedModule`):** Runs `dafny audit dfyconfig.toml`, verifies summary-count agreement, and requires every finding to map via `matchGeneratedLines` to a generated `.dfy.gen` line containing an explicit Swift-emitted `{:axiom}` (`//@ extern`, `//@ extern opaque`, `//@ assume_final`) or `assume {:axiom}` (`//@ assume`). Any finding in `proofFiles`, authored lines, or unfilled `_pure` slots fails closed.
4. **TOCTOU-safe commit and `proof-manifest.json` (`commitWorkspace`):** Re-checks all input snapshots, output targets, and recursive SHA-256 dependency hashes (`stubModules`, `-sdk` `SDKSettings`, `-I`/`-F`/`-Xcc` paths) before atomically writing artifacts and `proof-manifest.json` (`verified: true`; `regen` and `check --emit-only` record `verified: false`). `lemmaswift freshness` re-plans and checks byte-for-byte artifact match plus `verified: true` without invoking Dafny.
