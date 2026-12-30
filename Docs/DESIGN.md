# Design

LemmaSwift verifies unmodified production Swift value code through `//@` line-comment specifications without modifying executable source, signatures, or imports. Every subsystem in [`tools/src/`](../tools/src/) follows three design principles:

1. **Compiler authority over syntax and static types:** Swift's official parser, typechecker (`swiftc`), in-process `sourcekitdInProc`, and SILGen witness tables own name binding, overload selection, generic substitution, and protocol witness resolution. LemmaSwift never re-implements Swift type inference or falls back to source-spelling heuristics.
2. **Pure algebraic value lowering:** Admitted Swift types, mutations, initializers, control flow, and thrown errors lower to immutable Dafny datatypes, explicit functional state threading, and A-normal-form (ANF) safety assertions—requiring zero heap objects and zero `reads`/`modifies` framing axioms.
3. **Zero hidden axioms:** Built-in support models in `__LemmaSwiftSupport.dfy` are 100% constructive and Dafny-verified. Every unverified assumption (`//@ extern`, `//@ extern opaque`, `//@ assume`, `//@ assume_final`) emits an explicit `{:axiom}` marker that `dafny audit` reconciles 1-to-1 against Swift source directives.

For pipeline structure and per-file responsibilities see [ARCHITECTURE.md](ARCHITECTURE.md); for formal proof claims and TCB boundaries see [SEMANTICS.md](SEMANTICS.md); for user-facing acceptance rules and directive syntax see [SUBSET.md](SUBSET.md) and [ANNOTATIONS.md](ANNOTATIONS.md).

---

## Compiler-Backed Frontend and Specifications

**Implementation:** [`tools/src/Compiler/sourcekit.swift`](../tools/src/Compiler/sourcekit.swift), [`tools/src/Compiler/annotations.swift`](../tools/src/Compiler/annotations.swift), [`tools/src/Compiler/spec.swift`](../tools/src/Compiler/spec.swift), [`tools/src/Compiler/resolve-specs.swift`](../tools/src/Compiler/resolve-specs.swift)

### Toolchain Pairing and Snapshot Integrity

Re-implementing any part of Swift's overload solver, contextual member lookup, `typealias` expansion, or generic substitution risks proving a different symbol or type than Swift actually compiles. LemmaSwift eliminates that class of bug by querying the live Swift toolchain under two strict invariants:

- **`dladdr` toolchain pairing (`SwiftCompiler.executable`):** At runtime, LemmaSwift locates the loaded `sourcekitd_initialize` symbol via `dladdr` and resolves `swiftc` from the exact same toolchain binary directory. Pairing `swiftc` with `sourcekitdInProc` by loaded image path prevents ABI, SDK, and standard-library drift when multiple Xcode or Swift toolchains exist on `PATH`. When `Int` is modeled as 64-bit, `SwiftCompiler.validateIntegerTarget` also verifies that any custom `-target` flag targets a 64-bit architecture.
- **UTF-8 snapshot hashing (`CompilerSession`):** SourceKit cursor, index, and expression-type queries operate on UTF-8 byte offsets. `CompilerSession` hashes every input buffer at session creation and re-runs `validateSnapshot()` around compiler queries so any concurrent file mutation fails closed rather than binding shifted byte offsets.
- **Fail-closed resolution:** If SourceKit cannot supply a canonical type or declaration USR for an expression, call target, or type reference—or if a compiler-resolved symbol does not match an explicitly modeled construct—translation aborts with a source-located diagnostic.

### Annotation Attachment and Specification Dialect Rewriting

`SourceAnnotations` ([`annotations.swift`](../tools/src/Compiler/annotations.swift)) extracts `//@` directives from token trivia, requiring each directive to appear on its own line. `AnnotationScanner` attaches directives by UTF-8 byte offset to four syntactic sites:

- **Declarations:** functions, initializers, computed properties, stored `static let`/`static var` constants, types, and extensions (rejecting declaration directives on nested local functions).
- **Loops:** `//@ invariant` on `while` and `for` loops, plus `//@ decreases` on `while` loops (`for` loops derive termination from their bounded range or sequence snapshot and forbid `//@ decreases`).
- **Statements and trailing block braces:** `//@ assert`, `//@ assume`, and `//@ ghost` attached to statements or immediately preceding a closing `}`.

Any `//@` comment not consumed by a valid attachment site fails closed as an orphan specification.

To keep contracts inside Swift's type system, [`spec.swift`](../tools/src/Compiler/spec.swift) parses each specification expression with `SwiftParser`, folds `==>` and `<==>` (right-associative, above `FunctionArrowPrecedence`) using `SwiftOperators`, rejects assignments, regexes, string interpolation, and arbitrary closures (allowing inline closures only on modeled pure collection combinators), and rewrites proof-dialect extensions into valid Swift calls against typed placeholder stubs:

- `\result` → synthesized result parameter/binding name; `\old(e)` → `<prefix>_old(e)`; `\index` → `<prefix>_index`.
- `a ==> b` → `(!(a)) || (b)`; `a <==> b` → `(!(!(a))) == (!(!(b)))` (double negation preserves `Bool`-only typing on `<==>` rather than allowing non-Boolean `==`).
- `perm(a, b)` → `<prefix>_perm(a, b)`.
- `forall(x: int|nat, body)` and `exists(x: int|nat, body)` → `<prefix>_(forall|exists)_(int|nat)({ (x: Swift.Int) -> Swift.Bool in return body })`.

### Shadow Helper Synthesis, Combined Body Cloning, and Ghost Remapping

Rather than building a custom name binder for comments, `SpecificationSource` ([`resolve-specs.swift`](../tools/src/Compiler/resolve-specs.swift)) emits temporary `__lemma_*` Swift helper functions into a shadow copy of the source file and lets `swiftc` and SourceKit typecheck them alongside the real declarations:

1. **Exact scope placement:** Helpers are emitted inside the enclosing nominal, extension, and generic context (mirroring generic parameters and `where` clauses). To allow appended `extension` helpers to reference `private` nested enclosing types without shifting source byte offsets, `exposePrivateNestedOwners` overwrites the 7 UTF-8 bytes of `private` in-place with 7 ASCII spaces; `NestedTypeScopeTable` qualifies ancestor-sibling nested type names.
2. **Declaration helpers:** `requires`, `ensures`, and declaration `decreases` synthesize standalone pure Swift functions with the declaration's parameters (and `\result` typed as `T`, `T?` for failable initializers, `Result<T, E>` for `throws(E)`, or `Result<T, any Error>` for untyped `throws`).
3. **Combined body cloning (`cloneCombinedBody`):** For body assertions, loop invariants/decreases, and `//@ ghost` bindings/mutations across functions, computed properties, and initializers, `SpecificationSource` clones each body **once** using reverse-ordered UTF-8 byte edits (`EditedSource`). All `//@ ghost` declarations and typed boolean/integer check markers are injected at their exact lexical offsets (`ProofSites`), preserving Swift's full lexical scoping, shadowing, and control-flow visibility in a single compiler pass.
4. **Offset-keyed USR remapping (`ProofContext`):** `LocalSyntaxCollector` walks the original declaration (including nested local function parameters and bodies), translates each identifier's original byte offset through `EditedSource.translatedOffset(_:)`, queries SourceKit in both the original declaration and the cloned helper, and maps `cloned.usr` back to `original.usr`. Ghost variables are assigned deterministic offset-keyed identities (`"ghost#\(owner)#\(ghost.offset)"`) rather than name-keyed IDs, preventing collisions when same-named ghost bindings appear in disjoint `if`/`else` or `switch` branches.

Because `swiftc` typechecks every rewritten specification helper, contracts automatically inherit Swift's exact scoping, `typealias`es, generic constraints, operator overloads, and `switch \result` exhaustiveness checks.

---

## Value Semantics and Initializers

**Implementation:** [`tools/src/Frontend/nominals.swift`](../tools/src/Frontend/nominals.swift), [`tools/src/Frontend/types.swift`](../tools/src/Frontend/types.swift), [`tools/src/Frontend/resolve.swift`](../tools/src/Frontend/resolve.swift), [`tools/src/Frontend/expressions.swift`](../tools/src/Frontend/expressions.swift), [`tools/src/Frontend/statements.swift`](../tools/src/Frontend/statements.swift), [`tools/src/Frontend/statements-switch.swift`](../tools/src/Frontend/statements-switch.swift), [`tools/src/Core/transform.swift`](../tools/src/Core/transform.swift)

### Pure Algebraic Nominals and Functional Mutation

`NominalCatalog` indexes local `struct`, `enum`, `extension`, and `typealias` declarations by compiler USR across all module sessions (flattening active `#if` blocks and resolving extensions declared through `typealias`es). `NominalModels` lowers each reachable value type on demand to an algebraic Dafny `datatype`:

- **`struct`:** Single constructor (`Make<Name>`) whose fields match the compiler-ordered stored properties (`static let` constants inline their compiler-checked initializer expressions; `willSet`/`didSet`, `lazy`, and property wrappers fail closed).
- **`enum`:** One constructor per compiler-bound case (fieldless, labeled or unlabeled associated payloads, generic, and `indirect` recursive datatypes, where Dafny's inductive datatype checker verifies inhabitation with zero axioms).
- **Copy-in/copy-out `mutating` methods and `\old(...)`:** Because Swift value types never share mutable heap aliases, a `mutating` method on `Self` lowers to a pure state-passing Dafny `method` taking immutable pre-state `self` and returning `(self: Self, res: R)` (`(self: Self)` for `Void`, or `(self: Self, res: SwiftResult<R, E>)` when throwing). `\old(expr)` in postconditions and body specifications binds against the entry receiver parameter. Mutating calls are supported as statements, assignment RHS values, and `if`/`guard` boolean or `nil`-comparison conditions, evaluating arguments left-to-right before updating the target binding.
- **Nested value-path updates (`pathUpdate`) and definite-init locals:** Compound mutations such as `self.items[i].count += 1` lower to copy-on-write functional reconstructions (`arr := arr[i := arr[i].(count := ...)]`) with bounds assertions on every subscript step. Uninitialized `let`/`var` locals (`var x: Int; if c { x = 1 } else { x = 2 }`) are tracked in `DafnyLowering.uninitializedLocals` so generated loop validity invariants skip locals not yet initialized before loop entry.

### Unified Initializer Lowering (`StructInitContext`, `enum`, and `Data`)

Unverified synthesized memberwise initializers (on structs without stored-property default values) and authored unverified initializers consisting of a 1-to-1 `self.field = param` bijection lower directly to `.construct` (using `fieldOrder` to evaluate call-site arguments strictly left-to-right even when parameters reorder fields).

Verified `init`, `init?`, and `init!` declarations lower to static factory methods returning `Self` or `Option<Self>` (registering `init!` in `implicitUnwraps` for compiler-selected unwrap contexts). [`lowerInitializerBody`](../tools/src/Frontend/resolve.swift) handles all verified initializers through three clean paths:

1. **Unified `struct` definite-initialization lowering (`StructInitContext`):**
   - Swift guarantees every struct initializer is either delegating (`self.init(...)`) on all non-nil paths or non-delegating on all paths, and `swiftc -typecheck` proves definite initialization before every field read, whole-`self` read, and exit.
   - `SelfInitDetector` inspects the body (skipping nested closures, local functions, and nested types) to classify delegation up front.
   - Before lowering the body, LemmaSwift allocates one `#init_field:<field.id>` local per stored field in declaration order. When **non-delegating**, stored-property default expressions are evaluated **once up front** into their `#init_field:*` locals (matching Swift's rule that defaults run before the body even if a failable `init?` returns `nil` early or overwrites the field); when **delegating**, `#init_field:*` locals are declared uninitialized so the delegated callee evaluates defaults.
   - The body lowers uniformly through `blockStatements`: bare `field` and `self.field` reads/writes access `#init_field:*`; whole-`self` writes (`self = expr`) unpack every field into `#init_field:*`; delegating `self.init(...)` (including inside branches or after `guard let`) unpacks the callee result into `#init_field:*` (or returns `None` on failable `self.init?`); and any whole-`self` read (`self`, `self.method()`, `self.computedProp`, early `return`, or end-of-body) synthesizes `.construct(ctor, fieldLocals)` on demand via `ctx.constructedSelf()`.
2. **`enum` initializers:** Declare `receiverID: Self`, assign `receiverID` via `self = .case(...)`, and support delegating `self.init(...)` and `self.init(rawValue:)`.
3. **`Foundation.Data` extension initializers:** Declare `receiverID: SwiftData` and support branching `self.init(...)` delegation and post-delegation statements on both `init` and `init?`.

### Raw-Value Enums, Single-Evaluation Optionals, and Exhaustive `switch`

- **Raw-value enums:** Enums backed by `Int`, fixed-width integers (`UInt8`..`UInt64`, `Int32`, `Int64`, `UInt`), or `String` lower `.rawValue` to an exhaustive `match` over cases and `EnumType(rawValue:)` to a single-evaluation chained conditional returning `Option<EnumType>` (using the module's text profile equality for `String` raw values and zero axioms).
- **Single-evaluation `Optional` matching (`.optionalMatch`):** `Optional<T>` lowers to `datatype Option<+T> = None | Some(value: T)` (including nested `T??`). Nil-coalescing (`a ?? b`), optional chaining over stored fields and collection `.count`/`.isEmpty`/subscripts (`a?.field`, `a?.count`, `a?[i]`), `if let`, `guard let`, `while let`, and optional `switch` all lower to `.optionalMatch`, evaluating the optional expression once, scoping the unwrapped binding strictly to the `Some` arm, and evaluating the `None` branch lazily (`while let` re-evaluates inside each iteration and breaks on `None`). Forced unwrap (`!`) and compiler-selected implicitly unwrapped optional (`T!`) coercions emit explicit `.Some?` assertions.
- **Exhaustive `switch`, pattern matching, and runtime traps ([`statements-switch.swift`](../tools/src/Frontend/statements-switch.swift)):**
  - Admits `switch` statements and expressions (in both bodies and specifications) over enums, `Optional`, and `Result` (including grouped patterns, `let`/`var` bindings, and single-level nested enum/`Optional`/`Result` patterns on single-payload cases), tuples (`switch (a, b)` evaluating elements once left-to-right), integers (including `..<`, `...`, and one-sided range patterns), `Bool`, `Character`, `String`, and structural `Equatable` structs or `opaque(equatable)` types (rejecting custom `~=` overloads).
  - Supports `if case` / `guard case`, unconditional `fallthrough` into non-binding cases, unlabeled tail `break` in switch arms, and non-capturing non-recursive local `func` helpers (inlined directly without heap closures).
  - Swift runtime checks (`assert`, `precondition`) lower to `assert cond;` and unconditional traps (`fatalError`, `preconditionFailure`, `assertionFailure`) lower to `assert false;`.

---

## Checked Integers, Bitwise Operations, and Slices

**Implementation:** [`tools/src/Core/ir.swift`](../tools/src/Core/ir.swift), [`tools/src/Core/transform.swift`](../tools/src/Core/transform.swift), [`tools/src/Core/dafny.swift`](../tools/src/Core/dafny.swift), [`tools/src/Core/dafny-support.swift`](../tools/src/Core/dafny-support.swift)

### `swiftChecked` vs. `mathematical` Integer Modes and Fixed-Width Types

LemmaSwift supports two per-module `integerModel` settings, while keeping specification expressions purely mathematical in both modes (see [SEMANTICS.md](SEMANTICS.md#verification-modes-and-value-domains)):

- **`swiftChecked` (default for single-file runs and configured modules):** Models 64-bit Swift `Int` via `SwiftInt` (`[-9223372036854775808, 9223372036854775807]`) and bounds collection sizes (`SwiftArray`, `SwiftSet`, `SwiftMap`, `SwiftData`) by `Int64.max`. Rather than relying on boundary-only subset types—which would unsoundly verify `(Int.max + 1) - 1`—[`DafnyLowering`](../tools/src/Core/transform.swift) normalizes every executable subexpression (including short-circuit `&&`/`||`, `switch` expressions, and loop conditions) into ANF temporaries with explicit intermediate overflow, division-by-zero, and `Int.min / -1` assertions in left-to-right evaluation order.
- **`mathematical`:** Opt-in unbounded Dafny `int` for Swift `Int` and unbounded collection counts, while still checking division by zero, subscript/slice bounds, and fixed-width integer bounds.
- **Fixed-width integers, ranges, and `random(in:)`:** `UInt8` (`SwiftUInt8`) and on-demand `UInt16`, `UInt32`, `UInt64`, `Int32`, `Int64`, and 64-bit `UInt` (`FixedIntKind`) enforce exact bit-width bounds in both integer modes. Division and remainder use toward-zero truncation (`JSTruncDiv` / `JSRem`) matching Swift rather than Dafny's Euclidean `/` and `%`. Modeled operations include `.min`/`.max`, trapping `T(_:)` and `advanced(by:)`, total `T(exactly:)` (`Option<T>`), two's-complement `T(bitPattern:)`, modular `T(truncatingIfNeeded:)`, `addingReportingOverflow` / `subtractingReportingOverflow`, `isMultiple(of:)`, `.bigEndian` (`ByteSwapUInt16/32/64`), and `UInt8(ascii:)`. `Range<T>` and `ClosedRange<T>` (`SwiftRange<T>` / `SwiftClosedRange<T>`) assert `lowerBound <= upperBound` on formation; `T.random(in:)` asserts non-emptiness and lowers to Dafny's nondeterministic assign-such-that (`:|`) with zero axioms.

### Zero-Axiom Pure-Arithmetic Bitwise and Shift Model

Lowering bitwise operations via Dafny fixed-width bitvectors (`bv8`..`bv64`) requires repeated `int` ↔ `bvN` casts that cause SMT bit-blasting timeouts on multi-byte codecs. Instead, [`dafny-support.swift`](../tools/src/Core/dafny-support.swift) emits constructive, zero-axiom recursive arithmetic definitions on demand (`Pow2`, `BitAndNat`, `BitOrBounded`, `BitXorBounded`, `BitShrNat`, width-specialized `BitAnd8..64` / `BitOr8..64` / `BitXor8..64` / `BitShl8..64` / `BitShr8..64`, and signed `Bit*Int`) accompanied by proved algebraic postconditions for common byte masks and shifts (`4`, `7`, `8` bits; masks `3`, `15`, `127`, `128`, `255`):

- **Unsigned types (`UInt8`..`UInt64`, `UInt`):** Shifts assert `0 <= shift < bitWidth` (left shift computes `(a * Pow2(s)) % 2^w`; right shift divides via `BitShrNat`), and bitwise complement `~x` lowers to `max - x`.
- **Signed `Int` and `Int64`:** `BitOrInt` and `BitXorInt` assert non-negative 64-bit operands (`0 <= a, b <= Int64.max`); `BitAndInt` requires 64-bit bounds with at least one non-negative operand (`a >= 0 || b >= 0`, handling negative masks via `a - BitAndNat(a, -b - 1)`); signed shifts (`BitShlInt`, `BitShrInt`) assert `0 <= a <= Int64.max` and `0 <= shift < 63` (plus `a * Pow2(s) <= Int64.max` on left shift); and `~x` lowers to `-x - 1`.

### `Foundation.Data` Non-Zero `startIndex` vs. Fail-Closed `ArraySlice<T>`

In Swift, slice types share their base collection's index space: slicing `let s = data[2..<5]` yields `s.startIndex == 2`, and `s[0]` traps at runtime. LemmaSwift handles `Foundation.Data` and `ArraySlice<T>` with complementary soundness strategies:

- **`Foundation.Data` (`MakeSwiftData(bytes: seq<SwiftUInt8>, startIndex: int)`):**
  - Carries structural invariant `0 <= startIndex` in both `swiftChecked` and `mathematical` modes, plus `|bytes| <= Int64.max && startIndex + |bytes| <= Int64.max` in `swiftChecked` (`DafnyContext.validity` propagates this invariant recursively through containers, optionals, `Result`, tuples, structs, enums, and loop invariants).
  - Fresh constructors (`Data()`, `Data(count:)`, `Data(bytes)`, `[UInt8] + Data`) set `startIndex == 0`; prefix and in-place growth operations (`d[..<hi]`, `d + other`, `append`, `insert(_:at:)`, `prefix`) preserve `d.startIndex`; lower-bounded slices and drops (`d[lo..<hi]`, `d[lo...hi]`, `d[lo...]`, `removeFirst`, `dropFirst`) advance `startIndex`; `d[i]` asserts `d.startIndex <= i < d.startIndex + |d.bytes|` and indexes `d.bytes[i - d.startIndex]`; and `d1 == d2` / `starts(with:)` compare `.bytes` only.
- **`ArraySlice<T>` (erased `startIndex`, fail-closed indexing):**
  - Array slicing (`a[lo..<hi]`, `a[lo...hi]`, `a[lo...]`, `a[..<hi]`, `a[...]`, `dropFirst`, `prefix`, `suffix`) produces `.arraySlice(T)`, lowered to a Dafny sequence with `startIndex` erased.
  - Element-level operations that do not expose slice indices (`Array(slice)`, `Data(slice)`, `count`, `isEmpty`, `first`, `last`, `+`, `==`, `Array.append(contentsOf:)`, `zip`, and non-indexed collection closures `map`/`compactMap`/`filter`/`allSatisfy`/`contains(where:)`/`first(where:)`) are supported, while raw index operations (`slice[i]`, `slice.startIndex`, `slice.endIndex`, `firstIndex(where:)`, `lastIndex(where:)`) are rejected fail-closed so a non-zero-based `ArraySlice` is never unsoundly treated as 0-indexed.

---

## Strings and String Indices

**Implementation:** [`tools/src/Core/text.swift`](../tools/src/Core/text.swift), [`tools/src/Core/dafny-support.swift`](../tools/src/Core/dafny-support.swift), [`tools/src/Core/transform.swift`](../tools/src/Core/transform.swift), [`tools/src/Core/builtins.swift`](../tools/src/Core/builtins.swift)

### Text Profiles: `opaque` vs. `asciiNoCR`

Dafny 4.11 (`unicode-char = true`) models `string` as a sequence of Unicode scalars (`seq<char>`), whereas Swift `String` is a collection of extended grapheme clusters (`Character`) whose `==` is Unicode canonical equivalence (`"\u{E9}" == "e\u{301}"`, `"\r\n".count == 1`). Equating Swift `String` naively with Dafny `string` would be unsound for both `==` and `.count`. LemmaSwift therefore requires each module to select an explicit, versioned `textProfile` (stamped into generated headers and hashed in `proof-manifest.json`; string interpolation is rejected in all profiles):

| `textProfile` | Identity & Dafny Carrier | Caller Premise | Admitted Operations |
| --- | --- | --- | --- |
| `opaque` | `opaque-canonical-unicode-1`<br>`datatype SwiftText = OpaqueText(canonical: string)` | **None** (any valid Unicode `String`) | Arbitrary non-interpolated Unicode literals (NFC-normalized at compile time via `precomposedStringWithCanonicalMapping`), `==`, `!=`, `.isEmpty`, `Set<String>`, `Dictionary<String, V>`, `[String].contains`, and `String` raw-value enums. Rejects `.count`, `+`, prefix/suffix checks, `Character`, and indexing. |
| `asciiNoCR` *(default)* | `ascii-no-cr-1`<br>`type SwiftText = s: string \| IsASCIIWithoutCR(s) && \|s\| <= Int64.max` | Every input `String` is 7-bit ASCII without `\r` (`c < 128 && c != 13`) | All `opaque` operations (on ASCII-no-CR literals/values) plus `.count`, `+` (checked `<= Int64.max`), `<`/`<=`/`>`/`>=`, `.hasPrefix`, `.starts(with:)`, `.hasSuffix`, `.uppercased()`, `.lowercased()`, `.first`, `.last`, `.prefix(_:)`, `.dropFirst(_:)`, `.dropLast(_:)`, `Substring` conversions, function-local `String.Index` slicing/subscripting, `Character` (`SwiftCharacter`, `Array(str)`, `append`, `for c in str` / `.reversed()`, collection closures), and pure ASCII `Int(str)` / `T(str, radix:)` (`2...36`). |

- **Why `opaque` is sound with zero axioms:** Two Swift strings are `==` iff their canonical NFC scalar sequences are identical, and `s.isEmpty` holds iff `NFC(s) == ""`. Wrapping canonical strings in the inductive `OpaqueText` datatype—without ever projecting `.canonical`—proves distinct NFC literals unequal by constructor injectivity, equates canonically equivalent literal spellings (`"é"` and `"e\u{301}"`), and emits zero `{:axiom}` declarations.
- **Why `asciiNoCR` is sound:** Excluding non-ASCII scalars and `\r` eliminates canonical-equivalence collisions and the sole ASCII multi-scalar grapheme cluster (`\r\n`), making scalar equality, additive `.count` across `+`, `AsciiLexLess` (paired with the proved zero-axiom `AsciiLexLessStrictTotalOrder` lemma), and constructive radix parsing exact.

### Provenance-Checked Function-Local `String.Index` (`SwiftTextIndex`)

In Swift, a `Substring` shares buffer indices with its base `String` (`let sub = "xxabc"[idx2...]` has `sub.startIndex` at offset 2, whereas `String(sub).startIndex` is at offset 0), and mutating or reassigning a `var s: String` invalidates previously obtained indices even if the new string has equal character content.

Under `asciiNoCR`, LemmaSwift models `String` and `Substring` uniformly as `SwiftText` (avoiding wrapper overhead on `String ==`, `Set<String>`, and `Dictionary<String, V>`) while tracking index provenance explicitly through a 3-field `SwiftTextIndex`:

```dafny
type SwiftTextOrigin = n: int | n >= 1 witness 1
datatype SwiftTextIndex = SwiftTextIndex(source: SwiftText, origin: int, offset: int)
function SwiftTextIndexEq(a: SwiftTextIndex, b: SwiftTextIndex): bool
  requires a.origin > 0 && a.source == b.source && a.origin == b.origin
{
  a == b
}
```

1. **Dynamic monotonic origins (`DafnyLowering`):** Every `String`/`Substring` parameter and local binding receives a distinct positive provenance ID (`allocateConstantTextOrigin` when all text bindings in the function are immutable, or a per-function monotonic `textOriginCounter: SwiftTextOrigin` incremented on every local binding, loop iteration binding, and `var` reassignment/mutation; anonymous rvalue string expressions receive distinct non-positive origins so `s1.startIndex == "abc".startIndex` fails closed).
2. **Bounds and provenance assertions:** `startIndex` and `endIndex` attach the receiver's current `(source, origin)`. Every `index(_:offsetBy:)`, character subscript `s[i]`, slice (`s[a..<b]`, `s[..<i]`, `s[i...]`), and index comparison (`i == j` / `i != j` via `SwiftTextIndexEq`) asserts both `0 <= offset <= |s|` (or `< |s|`) and exact `(source, origin)` agreement with the receiver's current origin—blocking `sub[String(sub).startIndex]`, cross-variable aliasing, and stale post-mutation indices.
3. **Strict function-local isolation:** `validateVerificationFunctions` ([`builtins.swift`](../tools/src/Core/builtins.swift)) and nominal/collection type checks forbid `String.Index` in function parameters, return values, thrown errors, function/method call arguments, struct fields, enum payloads, `Set`, and `Dictionary`, ensuring provenance IDs never escape the function that allocated them.

---

## Equality, Hashing, Collections, and Closures

**Implementation:** [`tools/src/Compiler/sourcekit.swift`](../tools/src/Compiler/sourcekit.swift), [`tools/src/Frontend/nominals.swift`](../tools/src/Frontend/nominals.swift), [`tools/src/Frontend/types.swift`](../tools/src/Frontend/types.swift), [`tools/src/Frontend/expressions.swift`](../tools/src/Frontend/expressions.swift), [`tools/src/Frontend/expressions-stdlib.swift`](../tools/src/Frontend/expressions-stdlib.swift), [`tools/src/Frontend/statements.swift`](../tools/src/Frontend/statements.swift), [`tools/src/Core/dafny.swift`](../tools/src/Core/dafny.swift), [`tools/src/Core/dafny-support.swift`](../tools/src/Core/dafny-support.swift)

### Whole-Module SILGen Witness-Table Verification

Dafny's `==`, `set<T>`, and `map<K, V>` compare values structurally. Mapping Swift `Equatable` and `Hashable` to Dafny structural equality is sound **if and only if** Swift dispatches `==` and `hash(into:)`/`hashValue`/`_rawHashValue(seed:)` to structural witnesses rather than custom implementations. SourceKit call-site `cursorinfo` alone is not sufficient: when a protocol extension (such as `extension Equatable where Self: Identifiable`, locally or in an imported `.swiftmodule`) overrides `==`, SourceKit still reports `Swift.Equatable.==` at `a == b`.

LemmaSwift closes this completely via a lazy, whole-module **SILGen witness-table oracle** (`WitnessTableEvidence` in [`sourcekit.swift`](../tools/src/Compiler/sourcekit.swift) and `verifyStructuralWitness` in [`nominals.swift`](../tools/src/Frontend/nominals.swift)):

1. When a module queries `supportsEquality` or `supportsHashability` on any local nominal type, LemmaSwift invokes `swiftc -emit-silgen -whole-module-optimization` once on unmodified module sources in an isolated temporary directory and caches the parsed `sil_witness_table` thunks and callee `function_ref` graphs.
2. A local `struct` or `enum` passes structural `Equatable` verification iff:
   - `NominalCatalog.explicitWitnessDeclarations` (collected across all `compilationSources`) contains no handwritten `==`, `__derived_struct_equals`, or `__derived_enum_equals` on the type;
   - its `Equatable.==` witness thunk dispatches either to compiler-synthesized `__derived_struct_equals` / `__derived_enum_equals` (whose SIL body calls only `vettedStdlibEqualsRefs`, validated local nominal `__derived_*_equals` callees, or registered `opaque(equatable)` `==` witnesses—blocking field-level free `==` hijacks) **or** to exact Swift stdlib `RawRepresentable.==` on a raw-value `enum` or single-stored-`rawValue` `struct` whose `RawRepresentable.rawValue!getter` thunk is pure and non-overridden; and
   - every substituted stored field or enum payload recursively satisfies `supportsEquality`.
3. Structural `Hashable` additionally requires no explicit `hash(into:)`, `hashValue`, or `_rawHashValue(seed:)` declarations, `Hashable` witness thunks dispatching strictly to the type's synthesized witnesses (calling only `vettedStdlibHashRefs`) or exact stdlib `RawRepresentable` thunks, and recursive `supportsHashability` on all components. Benign marker protocols (such as `Codable`, `Sendable`, or app-local markers) are admitted automatically whenever SILGen confirms structural synthesis.
4. **Derived `Comparable` and `min`/`max`:** Value types may define verified custom `static func <` (as well as `-`, `+`, and `^`). Derived `<=`, `>`, `>=` and `Swift.min` / `Swift.max` are admitted only when `verifyComparableDefaultWitnesses` confirms in SILGen that `#Comparable."<"` dispatches to the verified `<` USR and `<=`, `>=`, `>` dispatch to the exact Swift stdlib default thunks, lowering via left-to-right single-evaluation `.letIn` bindings that preserve Swift's exact tie-breaking (`min(a, b)` returns `a` on ties) with zero axioms.

### `Set<T>` and `Dictionary<K, V>`

`Set<T>` and `Dictionary<K, V>` lower to `SwiftSet<T>` / `SwiftMap<K, V>` in `swiftChecked` mode (`set<T>` / `map<K, V>` in `mathematical` mode), intentionally omitting hash values and iteration order because Swift's `Hasher` is randomly seeded per process:

- **Modeled `Set` and `Dictionary` surface:** Set literals, `Set()`, `Set(seq)` and `formUnion` (via constructive `SeqToSet`), membership, algebra (`union`, `intersection`, `subtracting`), relational predicates (`isSubset`, `isSuperset`, `isStrictSubset`, `isStrictSuperset`, `isDisjoint` against `Set<T>` or `[T]`), and mutating `insert`/`remove`/`removeAll()`; dictionary literals, empty initializers (`[:]`, `[K: V]()`, `Dictionary<K, V>()`), optional-returning lookup `d[k]`, assignment/removal (`d[k] = v`, `d[k] = optV`, `d[k] = nil`, `updateValue`, `removeValue`, `removeAll()`), `keys.contains`, and `merging(_:uniquingKeysWith:)`. Non-distinct executable dictionary literals enforce Swift's runtime duplicate-key trap via `MapAddUnique`.
- **Balanced `MapFromSeq` for large distinct literals:** Deeply nested `map[k1 := v1, ...]` terms slow Z3's map-axiom instantiation on large lookup tables. When a dictionary literal has statically distinct constant keys and exceeds 16 key/value arguments (> 8 entries; `.dictionaryDistinctLiteral`), [`dafny.swift`](../tools/src/Core/dafny.swift) groups entries into 8-pair sequence chunks, concatenates them in a balanced binary tree, and passes the sequence to on-demand `function {:opaque} MapFromSeq<K, V>` whose proved quantifiers give direct lookup without unfolding.
- **`Foundation.Data` key normalization:** Because `Data.==` compares `.bytes` while `SwiftData` carries `startIndex`, `Data` is barred from composite/generic structural `Equatable` and `Hashable` (`supportsEquality(.data) == false`, `supportsHashability(.data) == false`). Direct `Set<Data>` and `Dictionary<Data, V>` operations instead normalize every `Data` key to `MakeSwiftData(d.bytes, 0)` on construction, lookup, update, and removal (`DataIndexContract.normalizesDataKey`), paired with the `DafnyContext.validity` invariant `forall dk :: dk in s ==> dk.startIndex == 0` in both integer modes (and `.dataUnknownStartIndex` nondeterministic `startIndex` abstraction on values returned by `Set<Data>.insert`/`remove`).

### Inline Collection Closures and `for-in` `\index`

First-class function values (`(A) -> B`) and escaping closures are outside the verified subset. Instead, LemmaSwift lowers inline collection closures (`{ x in ... }` or `$0`/`$1`, without capture lists or `throws`/`async`) across two tiers:

1. **Total expression closures ([`expressions-stdlib.swift`](../tools/src/Frontend/expressions-stdlib.swift), [`transform.swift`](../tools/src/Core/transform.swift)):**
   - `allSatisfy` → universal quantifier `forall i | 0 <= i < |xs| :: P(xs[i])` (over `[T]`, `ArraySlice<T>`, `Data`, `asciiNoCR` `String`).
   - `contains(where:)` → existential quantifier `exists i | 0 <= i < |xs| :: P(xs[i])` (same receivers).
   - `map` (over `[T]`, `ArraySlice<T>`, `asciiNoCR` `String`) and `zip(a, b).map` (over `[T]`, `Data`) → Dafny sequence comprehensions `seq(n, i requires 0 <= i < n => ...)`.
   - `filter` (and `Array.removeAll(where:)` via negated filter), `compactMap`, `first(where:)`, `firstIndex(where:)` (and `firstIndex(of:)`), and `lastIndex(where:)` → transparent, zero-axiom recursive helpers `SeqFilter`, `SeqCompact`, `SeqFirst`, `SeqFirstIndex`, and `SeqLastIndex` (on `Data`, `firstIndex`/`lastIndex` shift optional results by `+ d.startIndex` via `.dataShiftOptionalIndex`).
   - `Dictionary.merging(_:uniquingKeysWith:)` → inline Dafny map comprehension guarded by `MapKeysUnionBound` under `swiftChecked`.
   - **Totality and quantified ghost safety blocks:** `BuiltinDescriptor.closureSafety` and `requireTotalClosureBody` reject partial/imperative operations inside Tier 1 closures (`/`, `%`, indexing/slicing, force-unwrap, dynamic radices, unordered dynamic ranges, `try`, and non-`//@ pure` calls). Because checked arithmetic (`$0 + 1`), shifts, or `//@ pure` callee preconditions inside a closure can still trap at runtime, `DafnyLowering.lowerClosureExpression` evaluates collection receivers once in ANF and emits a universally quantified Dafny `forall` ghost proof block discharging all body assertions across every element before emitting the pure logical term.
2. **Loop-desugared closures ([`statements.swift`](../tools/src/Frontend/statements.swift)):**
   - `reduce(_:_:)` (in binding initializers or `return` positions over `[T]`, `Data`, `asciiNoCR` `String`, and `Range<Int>`/`ClosedRange<Int>`, unrolling constant `Range<Int>` up to 16 iterations) and `forEach(_:)` (in statement position over `[T]` and `Data`) desugar directly to checked imperative loops supporting multi-statement bodies, outer local variable updates, and early step `return` via labeled blocks.
3. **`for` loops and zero-based `\index`:**
   - `for` loops over `[T]`, `Data`, `asciiNoCR` `String`, `.reversed()`, `lo..<hi` / `lo...hi` (and `.reversed()`), `where` filters, and `zip(...)` snapshot non-variable sequences and track a zero-based iteration counter exposed as `\index` in `//@ invariant`, `//@ assert`, `//@ assume`, and `//@ ghost` clauses.

---

## Generics and Extensions

**Implementation:** [`tools/src/Frontend/nominals.swift`](../tools/src/Frontend/nominals.swift), [`tools/src/Frontend/types.swift`](../tools/src/Frontend/types.swift), [`tools/src/Frontend/extract.swift`](../tools/src/Frontend/extract.swift), [`tools/src/Frontend/resolve.swift`](../tools/src/Frontend/resolve.swift), [`tools/src/Core/dafny.swift`](../tools/src/Core/dafny.swift)

- **Type parameters (`T` and `T(==)`) and `where` clauses:**
  - Verified free functions, methods, `struct`s, `enum`s, and specialized generic `typealias`es may declare type parameters `<T, ...>` (including `Void` instantiations such as `Box<Void>`), relying entirely on `swiftc` and SourceKit for call-site type inference and overload resolution.
  - Unconstrained parameters lower to Dafny `T`. Constraints `T: Equatable` and `T: Hashable` (in generic parameter lists or `where` clauses) are resolved through SourceKit (`resolvedSwiftEqualityConstraint`) to exact `Swift.Equatable` (`s:SQ`) or `Swift.Hashable` (`s:SH`)—rejecting shadowed local protocols—tracked distinctly (`equatableGenerics` vs. `hashableGenerics`), and lowered to Dafny `T(==)`.
  - **Why `T(==)` is sound:** Every concrete type argument supplied to a generic function or nominal is checked at translation time against `supportsEquality` (for `Equatable`) or `supportsHashability` (for `Hashable`), guaranteeing structural equality and blocking non-hashable types such as `opaque(equatable)` or unnormalized `Foundation.Data` from entering `T: Hashable`.
- **Constrained and external extensions:**
  - Extensions on local generic value types support `where T: Equatable`, `where T: Hashable`, concrete same-type requirements (`where T == ConcreteType`, applied via `NominalModels.withSameTypeSubst`), and empty conditional marker conformances (`extension Box: Codable where T: Codable {}`).
  - Extensions on `Foundation.Data`, `Foundation.UUID`, `Swift.String`, and audited `//@ extern opaque(...)` types may declare verified methods, verified computed properties, `//@ extern` declarations, nested value types (`struct`/`enum`), and (on `Foundation.Data`) verified `init` / `init?` initializers.
- **Stateless methods on `class` owners and `//@ assume_final`:**
  - Non-generic `class` declarations and extensions may contain nested value types (`struct`/`enum`), verified `static func`s, and stateless (`self`-free) instance methods without modeling heap references or mutable object state.
  - Because a subclass override in Swift could violate a verified instance method's contract under dynamic dispatch, stateless class instance methods require either `private` (permitted even on stateful non-generic classes because `self` is unused and overrides cannot exist) or `final` on a fieldless class (no stored properties or observers).
  - For comments-only brownfield code where a fieldless class is not marked `final`, adding `//@ assume_final` alongside `//@ verify` admits the stateless instance method and emits `lemma {:axiom} <name>_assume_final()` so `dafny audit` explicitly reports the non-override assumption.

---

## Error Handling

**Implementation:** [`tools/src/Core/ir.swift`](../tools/src/Core/ir.swift), [`tools/src/Compiler/resolve-specs.swift`](../tools/src/Compiler/resolve-specs.swift), [`tools/src/Frontend/expressions.swift`](../tools/src/Frontend/expressions.swift), [`tools/src/Frontend/expressions-stdlib.swift`](../tools/src/Frontend/expressions-stdlib.swift), [`tools/src/Frontend/statements.swift`](../tools/src/Frontend/statements.swift), [`tools/src/Core/transform.swift`](../tools/src/Core/transform.swift), [`tools/src/Core/dafny.swift`](../tools/src/Core/dafny.swift), [`tools/src/Core/dafny-support.swift`](../tools/src/Core/dafny-support.swift)

- **`Result<T, E>` and Swift 6 typed `throws(E)`:**
  - `Swift.Result<T, E>`, `func ... throws(E) -> T`, and throwing computed getters (`var p: T { get throws(E) }`) lower to the zero-axiom algebraic carrier `datatype SwiftResult<+T, +E> = Ok(value: T) | Err(error: E)` (`SwiftResult<(), E>` when returning `Void`).
  - `mutating func ... throws(E)` returns `(self: Self, res: SwiftResult<T, E>)`, preserving mutations applied to `self` prior to throwing along both `Ok` and `Err` outcomes.
  - `//@ pure` throwing functions CPS-lower `.tryPropagate` steps (`lowerPureExpression`) into closed-form pure `function ... : SwiftResult<T, E> by method { ... }` definitions.
- **Untyped `throws` via zero-axiom `SwiftAnyError`:**
  - Untyped `func ... throws -> T` (and `get throws`) sets `errorType = .anyError`, lowering to on-demand `datatype SwiftAnyError = AnyError` (`SwiftResult<T, SwiftAnyError>`).
  - `supportsEquality(.anyError)` and `supportsHashability(.anyError)` are both `false` (matching Swift, where `any Error` is neither `Equatable` nor `Hashable`). Because neither code nor `//@ ensures` can compare two `any Error` or `Result<T, any Error>` values with `==`, erasing concrete thrown errors to `AnyError` cannot prove false equalities between distinct errors and introduces zero `{:axiom}` findings.
- **Contracts, `throw`, `try` / `try?`, widening, and `do`/`catch`:**
  - `SpecificationSource` types `\result` as `Swift.Result<T, E>` or `Swift.Result<T, any Swift.Error>` (`Swift.Void` for `Void`), so `swiftc` natively typechecks `switch \result { case .success(let v): ... case .failure: ... }` postconditions.
  - `throw expr` never discards `expr` unchecked: modeled error values, `catch let e` bindings, and audited `//@ extern` error initializers/factories are evaluated and checked for runtime traps before returning `Err(e)` or `Err(AnyError)`.
  - `try call(...)` and `try result.get()` propagate matching typed errors and automatically **widen** typed `Err(e: E)` to `Err(AnyError)` inside untyped `throws` scopes (`resolvePropagatedErrorType`); calling an untyped `throws` function inside a typed `throws(E)` function fails closed unless caught.
  - `try? expr` converts `Ok(v)` to `Some(v)` and `Err(_)` to `None` with Swift's optional flattening (rejecting nested throwing subexpressions inside a single `try?`).
  - `do` / `do throws(E)` / `catch` lowers via labeled Dafny blocks and `catchStack`: both typed and untyped `do` blocks support exhaustive catch-all `catch` / `catch let e` handlers (with rethrow support), and typed `do` blocks additionally support enum-case `catch` patterns with automatic rethrow of uncovered cases (downcast/pattern catches on untyped `do`, `try!`, throwing initializers, and `rethrows` fail closed).

---

## External Boundaries, Opaque Types, and Stub Modules

**Implementation:** [`tools/src/CLI/config.swift`](../tools/src/CLI/config.swift), [`tools/src/Compiler/sourcekit.swift`](../tools/src/Compiler/sourcekit.swift), [`tools/src/Frontend/extract.swift`](../tools/src/Frontend/extract.swift), [`tools/src/Frontend/types.swift`](../tools/src/Frontend/types.swift), [`tools/src/Frontend/resolve.swift`](../tools/src/Frontend/resolve.swift), [`tools/src/Frontend/expressions-stdlib.swift`](../tools/src/Frontend/expressions-stdlib.swift), [`tools/src/Core/dafny.swift`](../tools/src/Core/dafny.swift), [`tools/src/Core/dafny-support.swift`](../tools/src/Core/dafny-support.swift)

### Built-In `Foundation.UUID` and Audited `//@ extern opaque` Types

- **Built-in `Foundation.UUID` (`SwiftUUID`):** Foundation fixes `UUID` as an immutable 128-bit value with total structural `Equatable` and `Hashable`. LemmaSwift emits `type SwiftUUID(==, !new)` on demand in `__LemmaSwiftSupport.dfy` with **zero `{:axiom}` findings**, supporting value passing, nominal storage, `==`/`!=`, `Set<UUID>`, and `Dictionary<UUID, V>`.
- **User-declared `//@ extern opaque` types:** External or unmodeled non-generic types manipulated abstractly by verified code are declared on an empty `extension T {}` (with no inheritance clause, `where` clause, or body members) or directly on a non-generic `struct`/`enum`/`class` declaration (outside functions, protocols, and `#if` blocks) at one of three capability levels:
  - `//@ extern opaque` → `type {:axiom} T(!new)` (value passing and storage in structs/enums/collections; forbids `==` and `Set`/`Dictionary` keys).
  - `//@ extern opaque(equatable)` → `type {:axiom} T(==, !new)` (adds `==`/`!=` and structural `Equatable` containment).
  - `//@ extern opaque(hashable)` → `type {:axiom} T(==, !new)` (adds `Set<T>`, `Dictionary<T, V>` keys, and structural `Hashable` containment).
- **Compiler conformance probes and zero structural leakage:** `opaqueProbeDeclarations` synthesizes compile-time `__reqEq<E: Swift.Equatable>` / `__reqHash<H: Swift.Hashable>` checks verified by `swiftc -typecheck` so an opaque declaration cannot claim a protocol conformance the Swift type lacks. Even when an opaque type's definition is visible in `compilationSources` or a stub module, LemmaSwift hides its stored properties, synthesizes no initializers, rejects `mutating` calls, and emits `type {:axiom}` with `!new` (heap-independent, without assuming `(0)` non-emptiness) so `dafny audit` reports every opaque type.

### Audited `//@ extern` Callables and the Ignored-Argument Allowlist

`//@ extern` marks trusted non-`mutating` functions/methods, computed properties, stored `static let`/`static var` constants (lowered as 0-arg functions/methods; standard C SI time macros `NSEC_PER_*` and `USEC_PER_SEC` are recognized directly by ClangImporter USR without axioms), and non-failable `init` declarations on `Swift.Error`-conforming types (verified by a `swiftc` `Error` probe and returning `SwiftAnyError`).

- **Dafny emission:** `//@ extern` + `//@ pure` emits `function {:axiom}` (deterministic, callable in specifications; forbidden on `-> Never` and when any parameter is unmodeled); impure `//@ extern` emits `method {:axiom}` (with `ensures false` on `-> Never` crash helpers), preserving authored `requires`/`ensures` and surfacing 1-for-1 in `dafny audit`.
- **Modeled defaults vs. compiler-checked ignored diagnostic arguments:**
  - Modeled parameters with default values stay in the Dafny signature and lower their default expressions into Dafny when omitted at call sites.
  - Diagnostic parameters on impure `//@ extern` declarations (compiler source-location defaults `#file`/`#fileID`/`#filePath`/`#function`/`#line`/`#column`, attributed parameters such as `@autoclosure () -> String`, unnamed `_` or unmodeled parameter types, and `String` parameters on contractless `//@ extern` error initializers) are omitted from the Dafny signature (`isModeled = false`).
  - Because Swift still evaluates arguments at the call site before entering the `//@ extern` callee, skipping an argument blindly could hide a runtime trap or mutation. LemmaSwift enforces two strict **compiler-checked allowlists**:
    1. **Omitted defaults (`isSafeOmittedExternDefault`):** Must be source-location macros on stdlib `String`/`StaticString`/integer types, plain non-interpolated literals on built-in stdlib types (`Bool`, integers, `Double`/`Float`, `String`/`Substring`/`StaticString`), `nil` on `Swift.Optional`, or empty `[]`/`[:]` on stdlib collections—rejecting trapping defaults and custom `ExpressibleBy*Literal` types.
    2. **Supplied ignored arguments (`validateIgnoredExternArgument` / `isSafeInterpolatedExpression`):** Must consist strictly of non-interpolated literals, source-location macros, non-IUO local/parameter/enum-case references, compiler-verified **stored** fields of modeled structs (rejecting arbitrary computed properties, custom operators, and IUO unwraps), tuples/arrays of allowlisted expressions, or string interpolations whose segments are allowlisted and typed as stdlib primitives (`Bool`, integers, `String`, `Character`) or types with verified-total `description`/`debugDescription` getters (rejecting `TextOutputStreamable` side effects).

### `compilationSources` and `stubModules` Isolation

Production Swift files often share types with unverified sibling files or `import` heavy external modules used only by unverified declarations in the same file. LemmaSwift supports offline, comments-only typechecking without leaking unverified code into proofs:

- **`compilationSources`:** Compiled by `swiftc` alongside `sources` so same-module nominal definitions, memberwise initializers, and `static let` constants resolve cleanly, while `translateModuleCore` extracts `//@ verify` and `//@ extern` declarations exclusively from `sources`. Any call from a verified declaration to an unverified function, computed property, or custom initializer in `compilationSources` is rejected fail-closed.
- **`stubModules`:** Entries of the form `"ModuleName:relative/path/Stub.swift"` in `lemmaswift.toml` are compiled in order via `swiftc -emit-module -parse-as-library` (inheriting SDK/target flags) into an ephemeral `-I` directory before typechecking, and every stub file's SHA-256 hash is pinned in `proof-manifest.json`. Soundness is enforced by three mechanical isolation rules:
  1. **Zero un-audited symbol or type references:** Every resolved `CompilerSymbol` (`moduleName`, `typeUSR`, and `secondarySymbols`) in verified signatures, bodies, contracts, and modeled nominals is checked; any reference to a stubbed module fails closed unless the type is explicitly declared `//@ extern opaque(...)`.
  2. **Symmetric `compilationSources` callable ban:** Verified code cannot invoke unverified helpers from sibling compilation files.
  3. **No retroactive extensions on modeled types or protocols:** Stub modules are forbidden from extending any modeled Swift standard-library or Foundation type or protocol (`Int*`, `UInt*`, `Bool`, `String`, `Substring`, `Character`, `Array`, `ArraySlice`, `Set`, `Dictionary`, `Optional`, `Result`, `Data`, `UUID`, `Range`, `ClosedRange`, `Sequence`/`Collection`, `BinaryInteger`/`Numeric`, `Equatable`, `Hashable`, `Comparable`, `Error`, `Codable`, `Custom*StringConvertible`)—checked both syntactically before compilation and semantically via a `CompilerSession` USR/`typeUSR` pass over compiled stubs to block `typealias` and cross-stub alias bypasses.

---

## Builtin Modeling and Zero Hidden Axioms

**Implementation:** [`tools/src/Core/builtins.swift`](../tools/src/Core/builtins.swift), [`tools/src/Core/ir.swift`](../tools/src/Core/ir.swift), [`tools/src/Core/dafny-support.swift`](../tools/src/Core/dafny-support.swift), [`tools/src/Core/dafny.swift`](../tools/src/Core/dafny.swift)

### Exhaustive `BuiltinDescriptor` Table (121 `BuiltinOp`s)

All modeled standard-library, numeric, range, `Foundation.Data`, collection, `Optional`, `Result`, and text primitives lower to a closed `enum BuiltinOp` containing **121 active cases** (4 core/meta, 4 `Optional`, 2 `Result`, 13 integer/fixed-width, 7 range, 26 `Foundation.Data`, 16 array/sequence, 11 `Set`, 7 `Dictionary`, and 31 character/text). Frontend recognition verifies SourceKit `moduleName` (`Swift` or `Foundation`) on constructors, members, subscripts, and operators so local declarations or retroactive extensions cannot spoof built-in semantics.

In [`Core/builtins.swift`](../tools/src/Core/builtins.swift), `BuiltinOp.descriptor` maps all 121 cases via an exhaustive `switch` (no `default:`) to a `BuiltinDescriptor` declaring six compile-time contracts:

1. **`arity`:** Exact operand count (`nil` only for variadic tuple, set, and dictionary literals).
2. **`evaluation` (`BuiltinEvaluationPolicy`):** `.eagerAll` (strict left-to-right ANF evaluation), `.nondeterministic` (`random(in:)` and `Set<Data>` member `startIndex` abstraction, barred from specs, closures, and `//@ pure` bodies), or `.specificationOnly` (`\old`, `perm`, barred from executable code).
3. **`dataIndex` (`DataIndexContract`):** Explicitly classifies every `Foundation.Data` and collection-key builtin as `.constructsZeroOrigin`, `.preservesReceiverStartIndex`, `.shiftsReceiverStartIndex`, `.readsRelativeToStartIndex`, `.readsBytesOnly`, or `.normalizesDataKey`.
4. **`closureSafety` (`BuiltinClosureSafety`):** Governs admissibility inside Tier 1 pure collection closures (`.total`, `.requiresConstantRadix`, `.requiresOrderedConstantRange`, or `.forbidden`).
5. **`textProfile` (`BuiltinTextProfileRequirement`):** `.none`, `.opaqueAndAscii`, or `.asciiNoCROnly`.
6. **`support` (`Set<BuiltinSupportFeature>`):** Drives on-demand helper emission in `DafnySupportNeeds`.

### `executablePreconditions`, `validateVerificationFunctions`, and Zero-Axiom Support

- **`executablePreconditions`:** `DafnyLowering` invokes `BuiltinOp.executablePreconditions` (an exhaustive `switch` over all 121 `BuiltinOp`s) to emit runtime trap assertions consistently in both imperative method bodies and quantified closure safety blocks across `swiftChecked` and `mathematical` modes.
- **`validateVerificationFunctions`:** Runs before Dafny emission to validate Core IR structural invariants across all datatypes and functions: `BuiltinDescriptor` arity and text-profile compatibility, `.specificationOnly` / `.nondeterministic` context isolation, `.construct` `fieldOrder` permutation validity, throwing/try scoping, lexical closure of synthetic `#...` binders, and function-local `String.Index` isolation.
- **On-demand `__LemmaSwiftSupport.dfy` with zero axioms:** `DafnySupportNeeds.collect` walks the module's IR and emits only the support types and functions referenced by that module, while `DafnyNameAllocator` reserves all Dafny keywords and support identifiers deterministically by Swift USR. Every built-in definition in `__LemmaSwiftSupport.dfy` is constructive and proved by Dafny with **strictly zero `{:axiom}` attributes and zero bodyless declarations**—ensuring pure verified Swift modules pass `dafny audit` with `0` findings.

---

## Workspaces, Proof Merging, and Audit Reconciliation

**Implementation:** [`tools/src/CLI/config.swift`](../tools/src/CLI/config.swift), [`tools/src/Core/dafny.swift`](../tools/src/Core/dafny.swift), [`tools/src/Trust/proof_additions.swift`](../tools/src/Trust/proof_additions.swift), [`tools/src/Trust/workspace.swift`](../tools/src/Trust/workspace.swift)

### Transparent `//@ pure`, Companion Lemmas, `_pure` Slots, and `//@ opaque`

Functions, methods, initializers, and computed properties annotated `//@ pure` can be called inside specifications and pure collection closures. [`dafny.swift`](../tools/src/Core/dafny.swift) lowers `//@ pure` declarations into Dafny `function ... by method { ... }` declarations (proving that the executable ANF-lowered `by method` body computes the exact value of the logical `function` body) in three modes:

- **Transparent `//@ pure` (default when `derivedLogicalBody` succeeds):** Loop-free pure bodies symbolically lower into a closed-form Dafny expression (`derivedLogicalBody`, propagating any `TranslationError` directly). The emitted `function f(...)` is transparent so Z3 unfolds small definitions automatically, while authored `//@ ensures` postconditions are emitted on a companion `lemma f_ensures(...) {}` where authors can add inductive proof bodies in `.dfy` without cluttering `function f`.
- **Imperative `//@ pure` (`*_pure` slot):** When a `//@ pure` function contains a loop (`while`, `for`, `reduce`) or `do`/`catch` that has no automatic closed-form expression, LemmaSwift emits `function f(...) { f_pure(...) } by method { ... }` paired with a bodyless `function f_pure(...)` slot for the author to define in `.dfy` (leaving `f_pure` bodyless is caught and rejected by `dafny audit`).
- **Opaque pure (`//@ pure` + `//@ opaque`):** Emits `function {:opaque} f(...)` with authored `ensures` clauses attached **directly to `f`'s header** and `reveal f();` at the top of `by method`. Callers receive `f`'s postconditions immediately without unfolding large or recursive definitions, while authored Dafny lemmas can selectively `reveal f();` with zero axioms.

### Additions-Only `ProofMerge` and Static `ProofAdditions` Gate

Each `[[modules]]` entry in `lemmaswift.toml` (allowing multiple modules to share a `sourceRoot` when their `sources` lists are disjoint, and allowing `proofRoot` to live outside Xcode target directories) manages read-only `<File>.dfy.gen` baselines, additions-only `<File>.dfy` files, immutable `__LemmaSwiftSupport.dfy`, optional standalone `proofFiles`, and `dfyconfig.toml` (`allow-warnings = false`, `unicode-char = true`).

When Swift sources change, `ProofMerge` re-anchors authored `.dfy` proof additions onto the newly generated `.dfy.gen` baseline using `CollectionDifference`, unique surrounding line anchors, declaration signature keys, `emptyBody` slots (`*_ensures`), and `bodylessSlotAnchor` slots (`*_pure`), failing closed on any modified/deleted baseline line or ambiguous anchor.

Before staging verification, `ProofAdditions.validate` ([`proof_additions.swift`](../tools/src/Trust/proof_additions.swift)) statically checks every merged `.dfy` file (and every standalone `proofFiles` entry against an empty baseline):

- **Exact line & token preservation:** Splits lines strictly on `\n` (banning `\r`, U+2028, and U+2029 in added lines so `\r` cannot terminate a Dafny `//` comment early), verifies that every `.dfy.gen` line appears intact and in order, lexes both files with a full Dafny lexer (handling nested `/* ... */` comments, `@"..."` verbatim strings, escapes, and attributes), and requires per-line token identity on every generated line.
- **Forbidden bypass scan:** Rejects any added token span containing `assume`, `expect`, `decreases *`, `include`, `{:axiom}`, `@Axiom`, `{:only}`, `@VerifyOnly`, `{:extern}`, `{:verify ...}` (unless `{:verify true}`), `{:termination ...}` (unless `{:termination true}`), or duplicating a generated `{:axiom}` / `assume {:axiom}` line.
- **Structural checks:** Rejects bodyless authored callables, forbids added `requires` on generated headers, enforces balanced non-wrapping delimiters across added runs inside generated bodies, and blocks added `return`/`break`/`continue` exits, bare `:=`/`:|` assignments, and block-level `var`/`const` shadowing in generated method bodies. In code review, authored `.dfy` diffs should also be reviewed alongside `.dfy.gen` baselines (see [SEMANTICS.md](SEMANTICS.md#proof-integrity-and-audit-gate)).

### Staged Verification, 1-to-1 `dafny audit` Reconciliation, and Manifest Freshness

`lemmaswift check` never writes unverified artifacts to `proofRoot`:

1. **Snapshot planning (`planWorkspace`):** Captures raw-byte in-memory snapshots of `lemmaswift.toml`, Swift `sources`, `compilationSources`, `stubModules`, `proofFiles`, and existing outputs, enforces symlink containment within `proofRoot` and immutability of `__LemmaSwiftSupport.dfy`, and translates and merges all modules in memory.
2. **Isolated staging and `dafny verify` (`verifyStagedModule`):** Writes planned artifacts into an ephemeral temporary directory (verifying modules concurrently per `LEMMASWIFT_JOBS`) and runs `dafny verify --verification-time-limit <T> dfyconfig.toml`. On failure, `annotateDafnyFailure` maps staged paths and line numbers back to `proofRoot` files (marked `[staged, not written to disk]`) and identifies the enclosing Swift declaration.
3. **Line-level `dafny audit` reconciliation (`auditStagedModule`):** Runs `dafny audit dfyconfig.toml`, requires the auditor's summary count to match parsed finding lines, and checks every finding against `generatedArtifacts`. A finding is authorized **if and only if** it occurs in a generated `.dfy` file (never in `proofFiles` or `__LemmaSwiftSupport.dfy`) and `matchGeneratedLines` maps it to a generated `.dfy.gen` baseline line carrying an explicit Swift-emitted `{:axiom}` (`//@ extern`, `//@ extern opaque`, `//@ assume_final`) or `assume {:axiom}` (`//@ assume`). Any unauthorized or authored audit finding fails verification.
4. **TOCTOU-safe commit and `proof-manifest.json` (`commitWorkspace`):** Re-verifies that no input snapshot, output target, or recursive SHA-256 dependency hash (`stubModules`, `-sdk` `SDKSettings`, `-I`/`-F`/`-Xcc` paths) changed during verification, then atomically writes updated artifacts and workspace-level `proof-manifest.json` last with `verified: true` (`regen` and `check --emit-only` record `verified: false`). `lemmaswift freshness` re-plans from current Swift sources and verifies byte-for-byte artifact equality plus `verified: true` without invoking Dafny.
