# [Proposal] Design: Swift Protocols and Witness-Passing Lowering to Dafny

> [!NOTE]
> ***Proposal* — Intentionally Not Yet Implemented:** This document is a forward-looking design proposal for a capability that is **not yet implemented** in `tools/` on purpose. It is staged here for design review before any implementation begins; see [SUBSET.md](../SUBSET.md) for what `lemmaswift` accepts today.

> **Status:** *Proposal* (intentionally not yet implemented — extends [DESIGN_SWIFT_GENERICS.md](../DESIGN_SWIFT_GENERICS.md) Stage 4 and addresses [SUBSET_TSPL.md](../SUBSET_TSPL.md) §23–25)  
> **Validation:** All Dafny 4.11 lowering prototypes in this document were verified directly against `dafny 4.11.0` (`dafny verify` and `dafny audit`).

---

## 1. Does It Make Sense to Support Swift Protocols?

**Short answer: Yes — selectively.**

- **Worth supporting (Tier 1 — Static-Dispatch Value Protocols):**
  - Generic constraints (`func f<T: P>(...)`, `where T: P`, and Swift 5.7 `some P` parameter sugar) over **value-semantic, pure protocols** (including `mutating` value-state transitions and `throws`).
  - Concrete, retroactive (`extension Int: P`), and conditional (`extension Array: P where Element: P`) conformances.
  - Non-recursive `associatedtype` requirements, protocol refinement, default implementations, and **proof-carrying protocol laws** (e.g., `Comparable` strict total order, custom `Equatable` equivalence, monoids/state machines/codecs).
  - **Why:** These are the idiomatic foundation of reusable verified Swift algorithms (`binarySearch`, `sort`, ordered maps/heaps, domain invariants shared across types). Because LemmaSwift's Value-Semantics Core already bans heap aliasing and mutable reference semantics, protocols in this subset lower cleanly to **zero-axiom, zero-heap value-level witness dictionaries** in Dafny 4.11 with **0 `dafny audit` findings**.
- **Not worth supporting in the value core (Explicit Non-Goals):**
  - **Dependency-injection / OOP service protocols** (`protocol StorageService: AnyObject`, async/I/O mocks common in brownfield iOS apps) — these belong behind `//@ extern` trust boundaries, not witness-table encoding.
  - **Boxed existentials (`any P`)** beyond the already-modeled `any Swift.Error`, and **opaque return types (`some P`)** — Dafny lacks first-class existential types and hiding a return type breaks caller reasoning unless encoded with separate existential machinery.
  - **Recursive associated-type hierarchies** (e.g., `Collection` where `SubSequence: Collection`) — cannot be finitely lifted into Dafny type parameters.
  - **Arbitrary imperative / side-effecting protocol requirements** (e.g., `print`, global I/O, non-deterministic `random`) — Dafny's function/method split makes storing `method`s inside first-class witness values impossible without moving to heap-allocated or preview-flag `trait`s (§3).

### Alignment with Swift and Hylo

Both **Swift** (via runtime protocol witness tables) and **Hylo** (via declaration-site trait checking, coherence, and explicit conformance evidence) separate **what a type is** from **evidence that it models a protocol/trait**:

- A generic function `func foo<T: P>(x: T)` is checked **once at its declaration site** against the abstract protocol `P`, not re-typechecked per call site like C++ templates.
- A conformance `extension Int: P` constructs a **witness** (a dictionary of associated types, parent-protocol witnesses, and requirement implementations) that is passed implicitly by the compiler at every call site `foo(x: 1)`.
- Coherence ensures that a concrete type has a unique conformance to `P` within a program, so two refinement paths to the same ancestor protocol agree on the same witness.

That witness-passing compilation model maps **directly** to modular verification in Dafny: verify `foo<T: P>` once against `P`'s witness specification and laws, verify each conformance `Int: P` once against `P`'s obligations, and connect them at call sites with zero axioms.

---

## 2. Why Lowering Protocols to Dafny Is Tricky

At first glance, a Swift protocol looks like a record of functions:

```swift
// Conceptual witness struct:
// struct P<Self> {
//   let refinement: Parent<Self>
//   let Q: Type
//   let f: (Self) -> Q
//   let g: () -> Void
// }
protocol P: Parent {
  associatedtype Q where Q: Equatable
  func f() -> Q
  static func g()
}
```

Turning that conceptual sketch into sound, auditable Dafny 4.11 hits **seven concrete obstacles**:

### Obstacle 1: Dafny's `function` vs. `method` Split
In Dafny, arrow types (`A -> B`, `A --> B`) can **only** hold pure, deterministic, terminating **`function`s** — never **`method`s**. Consider:

```swift
extension Int: P {
  typealias Q = Bool
  func f() -> Bool { print("hello \(self)"); return true }
}
```

If `Int_f` lowers to a Dafny `method Int_f(self: int) returns (res: bool)` (because of imperative loops without a pure model, non-determinism, or an imperative `//@ extern` like `print`), it **cannot** be stored in a `datatype` field `f: Self -> Q`. Conversely, if `f` is pure (or a `//@ pure` loop lowered via Dafny's `function ... by method`), it *is* a first-class `function` and fits directly into a value-level witness `datatype`.

### Obstacle 2: Lifting Associated Types
Dafny `datatype`s, `trait`s, and `function`s do not have associated type members (`let Q: Type`). Every `associatedtype Q` on `P` must be **lifted to an explicit type parameter** on the witness (`P_W<Self, Q>`) and threaded as an extra type parameter into every generic function constrained by `P`:

- `func foo<T: P>(x: T) -> T.Q` in Swift has 1 type parameter (`T`),
- `foo<T, Q>(w: P_W<T, Q>, x: T) -> Q` in Dafny has 2 type parameters (`T, Q`).

This works cleanly for **acyclic** associated-type graphs (including nested ones like `T.Iterator.Element`), but **cannot finitely terminate** for recursive associated-type constraints (`protocol Sequence { associatedtype SubSequence: Sequence }`) and prevents encoding `any P` existentials.

### Obstacle 3: Contracts and Algebraic Laws Without Axioms
A protocol signature alone is almost never enough to verify a generic algorithm. Verifying `minOf<T: Comparable>` or `binarySearch<T: Comparable>` requires knowing that `<` is irreflexive, asymmetric, and transitive.

- Putting `ensures` clauses on bodyless Dafny `trait` members causes **`dafny audit` to flag every single requirement as an unproved assumption** (verified empirically on Dafny 4.11; see §3).
- Encoding laws as a **`ghost predicate` on a subset type** (`type P_W<!Self(!new)> = w: P_Raw<Self> | P_Laws(w) witness *`) forces every conformance constructor to **prove** the laws once, gives every generic callee the laws automatically, and yields **0 `dafny audit` findings**.
- Subtlety: Dafny requires **`!Self(!new)`** on the witness type (non-variant `!` because `Self` appears left of `->`, and allocation-independent `(!new)` so universal quantifiers `forall x: Self :: ...` are permitted inside a subset-type predicate) and **`witness *`** (because a protocol witness type is possibly empty for an arbitrary `Self`).

### Obstacle 4: Retroactive and Conditional Conformances
You cannot lower `protocol P` by making `Self` directly `extends P` in Dafny:
- Built-in types (`int`, `bool`, `seq<T>`) cannot extend a user trait retroactively (`extension Int: P`).
- `static func` and `init` requirements have no `self` receiver.
- `mutating func` returns an updated `Self` value.
- Conditional conformances (`extension Array: P where Element: P`) take an element witness and construct a container witness.

Therefore, the Dafny representation must model the **conformance witness** as an explicit value parameterized by `Self`, never as subtyping on `Self`.

### Obstacle 5: Swift's Protocol Extension Dispatch Trap
In Swift, methods defined in `extension P` have **two different dispatch semantics**:

```swift
protocol P { func req() -> Int }
extension P {
  func req() -> Int { 1 }    // Default implementation of a requirement -> DYNAMIC (witness) dispatch
  func helper() -> Int { 2 } // Extension-only method -> STATIC dispatch
}
struct S: P {
  func req() -> Int { 10 }
  func helper() -> Int { 20 }
}
func callThroughP<T: P>(_ x: T) -> (Int, Int) { (x.req(), x.helper()) }
// callThroughP(S()) returns (10, 2) — NOT (10, 20)!
```

Lowering `helper` into the witness table would be **unsound** (it would verify `(10, 20)` when Swift executes `(10, 2)`). Only declarations declared inside `protocol P { ... }` belong in the witness; extension-only helpers are standalone generic functions taking `w: P_W<T>` and called statically.

### Obstacle 6: Diamond Refinement and Function Equality
Suppose `protocol B: A`, `protocol C: A`, and `protocol D: B, C`. If `D_Raw` simply embeds both `b: B_W<Self>` and `c: C_W<Self>`, a generic function over `D` could call `A`'s operations via `w.b.a` or `w.c.a`, and Z3 would **not** know they are the same witness! Worse, in Dafny you **cannot** write `w.b.a == w.c.a` because `A_Raw` contains function fields (`Self -> ...`), which do not support Dafny's `==`.

**Solution:** Flatten all transitive ancestor requirements into a single canonical witness record for `D`, and provide pure projection functions `D_to_B(w)` and `D_to_C(w)` that reconstruct `B_W` and `C_W` from the **exact same** canonical `A` fields. Coherence (`D_to_B(w).a` and `D_to_C(w).a` share identical fields) then holds by definition, with zero function-equality axioms.

### Obstacle 7: Compiler-Authority Gap (`sourcekitd` vs. Witness Tables)
LemmaSwift never guesses Swift overload or conformance resolution by name. While `sourcekitd` gives exact USRs and substituted types for declarations and references, it does **not** directly emit Swift's resolved witness-table expressions for arbitrary nested conditional conformances. LemmaSwift therefore needs a compiler-verified conformance lookup + `swiftc` probe (just as `LS-B16` already synthesizes `swiftc` probes for `Equatable`/`Hashable` on opaque types).

---

## 3. Dafny 4.11 Lowering Alternatives (Empirically Evaluated)

Four lowering strategies were evaluated and tested directly with `dafny 4.11.0`:

| Strategy | Pure `function` reqs | Imperative `method` reqs | Zero heap / usable in specs | Default Dafny 4.11 flags | `dafny audit` findings | Modular (per-decl) verification | Conditional conformances & Z3 unfolding | Verdict |
| --- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | --- |
| **1. Value-Level Witness Dictionary** (`datatype` of `function`s + `ghost predicate` laws + `witness *`) | Yes (incl. `mutating`, `throws`, `by method`) | No (must be pure or `by method`) | **Yes** | **Yes** | **0** | **Yes** | **Yes** — automatic concrete unfolding, zero termination issues | **Recommended (Tier 1)** |
| **2a. Value `trait` Witness** (`datatype extends trait`) | Yes | Yes | Yes | **No** — needs `--type-system-refresh --general-traits=datatype` | **Warnings on every bodyless trait `ensures`** | Yes | **Friction** — recursive conditional witnesses fail termination without extra measures; concrete unfolding blocked across trait upcast | **Deferred (Tier 2 candidate)** |
| **2b. Reference `trait` Witness** (`class extends trait`) | Yes | Yes | **No** (`new` allocates; unusable in `function`/specs) | Yes | **Warnings on every bodyless trait `ensures`** | Yes | Poor (heap framing + no pure construction) | **Rejected** |
| **3. `abstract module` + `refines`** (ML functors) | Yes | Yes | Yes | Yes | 0 | Yes | **Very poor** — every call site/nested type needs a new module instantiation | **Rejected** |
| **4. Whole-Program Monomorphization** | Yes | Yes | Yes | Yes | 0 | **No** — cannot verify generic libraries without callers | Blowup; fails polymorphic recursion | **Rejected as primary** |

### Empirical Dafny 4.11 Notes on Strategy 2a (`datatype extends trait`)
It is tempting to use Dafny 4's non-reference traits (`datatype Int_P extends P_Witness<int, bool> = MakeIntP`) to support both `function` and `method` requirements without heap allocation. Testing against `dafny 4.11.0` revealed three concrete blockers today:
1. **Preview flags required:** Both `--type-system-refresh` and `--general-traits=datatype` are required (without `--type-system-refresh`, Dafny 4.11 rejects assigning a `datatype` value to its parent `trait` type).
2. **`dafny audit` noise:** Every bodyless `trait` member carrying an `ensures` clause emits `Warning: Compiled/Ghost declaration has no body and has an ensures clause. Possible mitigation: Provide a body or add {:axiom}.` — directly violating LemmaSwift's 0-audit-findings standard for pure verified code.
3. **Conditional-conformance termination & unfolding:** A conditional witness `datatype Seq_P<E, EQ> extends P_Witness<seq<E>, seq<EQ>> = MakeSeqP(elem: P_Witness<E, EQ>)` fails Dafny's termination checker when calling `elem.f(...)` / `elem.g()` inside `Seq_P`, and Z3 fails to automatically unfold `foo(MakeSeqP(MakeIntP), [1, -2, 3]) == [true, false, true]` across the trait upcast.

By contrast, **Strategy 1 (Value-Level Witness Dictionary)** verified the exact same `Int_P` + `Seq_P(Int_P)` + `Comparable` examples under **default Dafny 4.11 flags**, with **0 `dafny audit` findings**, zero termination annotations, and automatic concrete unfolding in Z3.

---

## 4. Proposed Lowering Design (Tier 1: Pure Value-Level Witness Dictionaries)

### 4.1 Protocol Declaration → Raw `datatype` + Law `ghost predicate` + Subset Type

Given a Swift protocol annotated `//@ verify` (or a supported stdlib protocol):

```swift
//@ verify
protocol Parent {
  //@ pure
  //@ ensures \result >= 0
  func tag() -> Int
}

//@ verify
protocol P: Parent {
  associatedtype Q: Equatable
  //@ pure
  func f() -> Q
  //@ pure
  //@ ensures \result > 0
  static func g() -> Int
  //@ pure
  //@ ensures \result == self.f()   // post-state self
  mutating func bump() -> Q
}
```

LemmaSwift lowers `Parent` and `P` to:

```dafny
// Parent
datatype Parent_Raw<!Self(!new)> = Parent_Raw(
  tag: Self -> int
)
ghost predicate Parent_Laws<Self(!new)>(w: Parent_Raw<Self>) {
  forall self: Self :: w.tag(self) >= 0
}
type Parent_W<!Self(!new)> = w: Parent_Raw<Self> | Parent_Laws(w) witness *

// P (refining Parent; associated type Q lifted to type parameter)
datatype P_Raw<!Self(!new), !Q(==)> = P_Raw(
  parent: Parent_W<Self>,
  f: Self -> Q,
  g: () -> int,
  bump: Self -> (Self, Q)
)
ghost predicate P_Laws<Self(!new), Q(==)>(w: P_Raw<Self, Q>) {
  w.g() > 0 &&
  (forall self: Self :: var r := w.bump(self); r.1 == w.f(r.0))
}
type P_W<!Self(!new), !Q(==)> = w: P_Raw<Self, Q> | P_Laws(w) witness *
```

Key Dafny details:
- **`!Self(!new)`**: `!` marks `Self` invariant (required because `Self` appears to the left of `->`); `(!new)` asserts `Self` is allocation-independent (required by Dafny for `forall self: Self` in subset-type predicates, and true for every type in LemmaSwift's Value-Semantics Core).
- **`witness *`**: marks `P_W<Self, Q>` as possibly empty (an arbitrary `Self` need not conform to `P`).
- **Preconditions (`//@ requires`)**: When a requirement has preconditions, its field uses Dafny's partial arrow `-->` instead of `->`, and the law predicate guarantees domain sufficiency:

  ```dafny
  datatype Div_Raw<!Self(!new)> = Div_Raw(
    isZero: Self -> bool,
    div: (Self, Self) --> Self
  )
  ghost predicate Div_Laws<Self(!new)>(w: Div_Raw<Self>) {
    forall a: Self, b: Self :: !w.isZero(b) ==> w.div.requires(a, b)
  }
  type Div_W<!Self(!new)> = w: Div_Raw<Self> | Div_Laws(w) witness *
  ```

### 4.2 Requirement Kinds Mapping

| Swift Protocol Requirement | Witness Field Type in `P_Raw` | Notes |
| --- | --- | --- |
| `func f(_ a: A) -> B` | `f: (Self, A) --> B` (`->` if total) | Pure instance method |
| `static func g(_ a: A) -> B` | `g: (A) --> B` (or `() --> B`) | No `Self` parameter |
| `var prop: B { get }` | `prop: Self --> B` | Read-only computed property |
| `var prop: B { get set }` | `prop_get: Self --> B`, `prop_set: (Self, B) --> Self` | Value-semantic getter/setter pair |
| `init(_ a: A)` / `init?(_ a: A)` | `init_: (A) --> Self` / `(A) --> Option<Self>` | Pure value constructor |
| `mutating func m(_ a: A) -> B` | `m: (Self, A) --> (Self, B)` | Returns `(nextSelf, result)` |
| `func f(_ a: A) throws(E) -> B` | `f: (Self, A) --> SwiftResult<B, E>` | Composes with `DESIGN_THROWS.md` |
| `mutating func m(_ a: A) throws(E) -> B` | `m: (Self, A) --> (Self, SwiftResult<B, E>)` | Preserves `self` updates on `Err` |
| Imperative / effectful `func` (e.g. `print(...)`, non-pure `//@ extern`) | **Rejected in Tier 1** | Cannot populate a Dafny `function` arrow; requires pure model or `function ... by method` |

### 4.3 Associated Types and Constraints

1. **Topological lifting:** Collect all distinct associated types reachable from a protocol's own declarations and its ancestor protocols. Lift each into a type parameter on `P_Raw` / `P_W`, ordered deterministically by canonical USR.
2. **Associated-type constraints:**
   - `associatedtype Q: Equatable` (synthesized structural equality) → `Q(==)` (or an explicit `q_Equatable: Equatable_W<Q>` field once custom `Equatable` witnesses are enabled).
   - `associatedtype Q: OtherProto` → add `q_OtherProto: OtherProto_W<Q, ...>` as a witness field in `P_Raw`.
3. **Same-type constraints:** `where T.Q == Int` (or `where T.Q == U.Q`) unifies the lifted type parameter at the generic declaration site, eliminating the extra parameter and passing `int` (or a single shared `Q`) into `P_W<T, int>`.
4. **Cycle rejection (fail-closed):** If expanding associated-type constraints revisits a `(protocol, associatedType)` pair (e.g., `Sequence.SubSequence: Sequence`), reject at extraction/resolution time with a clear diagnostic.

### 4.4 Protocol Refinement and Diamond Coherence

- For a single-inheritance chain `P: Parent`, `P_Raw` embeds `parent: Parent_W<Self>`.
- For a diamond hierarchy `D: B, C` where `B: A` and `C: A`:
  - Flatten the transitive ancestor set `{A, B_own, C_own, D_own}` into `D_Raw` so `A`'s fields appear **once**.
  - Emit pure witness-projection functions `D_as_A(w)`, `D_as_B(w)`, `D_as_C(w)` that assemble the parent witnesses from `D_Raw`'s single canonical copy of `A`'s fields.
  - This guarantees diamond coherence without ever comparing function values (`==` on arrows is illegal in Dafny).

### 4.5 Concrete and Conditional Conformances

A concrete conformance `extension Int: P` (or `struct S: P`) lowers to a zero-argument witness constructor `function`:

```dafny
function Int_Parent(): Parent_W<int> {
  Parent_Raw((x: int) => if x >= 0 then x else -x)
}

function Int_P(): P_W<int, bool> {
  P_Raw(
    Int_Parent(),
    (x: int) => x > 0,
    () => 42,
    (x: int) => (x + 1, x + 1 > 0)
  )
}
```

A conditional conformance `extension Array: P where Element: P` lowers to a witness-transforming `function`:

```dafny
function Seq_P<E(!new), EQ(==)>(elem: P_W<E, EQ>): P_W<seq<E>, seq<EQ>> {
  P_Raw(
    Parent_Raw((xs: seq<E>) => |xs|),
    (xs: seq<E>) => seq(|xs|, i requires 0 <= i < |xs| => elem.f(xs[i])),
    () => elem.g(),
    (xs: seq<E>) => (xs, seq(|xs|, i requires 0 <= i < |xs| => elem.f(xs[i])))
  )
}
```

- **Where laws are proved:** Dafny checks `P_Laws(...)` on the return expression of `Int_P()` and `Seq_P(...)`. If a conformance fails a law or requirement postcondition, verification fails **at the conformance**, never silently at callers.
- **Looping implementations:** If a concrete conformance implements a pure requirement using a `while`/`for` loop, LemmaSwift's existing `//@ pure` `function ... by method` lowering produces a Dafny `function` symbol that can still be wrapped in the witness lambda `(x) => Int_f(x)`.
- **Complex proofs:** If a conformance needs an inductive proof to discharge `P_Laws` (e.g., proving transitivity of lexicographic `<` on a struct), the user adds a helper lemma in the `.dfy` additions-only file and invokes it via a `by { ... }` proof block or companion lemma.

### 4.6 Protocol Extension Default Implementations vs. Static Helpers

- **Default implementation of a protocol requirement (`extension P { func f() -> Q { ... } }`):**
  - Lowers to a standalone helper `function P_default_f<Self(!new), Q(==)>(w_parent: ..., self: Self): Q`.
  - Any conforming type that omits `f` (as reported by SourceKit resolving the witness to the default declaration) plugs `(x) => P_default_f(..., x)` into its witness constructor.
  - Any conforming type that overrides `f` plugs its own implementation into the witness constructor.
- **Non-requirement extension method (`extension P { func h() -> Bool { ... } }`):**
  - Does **not** appear in `P_Raw`.
  - Lowers to a generic function `function P_h<Self(!new), Q(==)>(w: P_W<Self, Q>, self: Self): bool`.
  - Calls to `x.h()` inside `<T: P>` resolve via SourceKit USR to `P_h(w, x)` (static dispatch), whereas concrete calls `s.h()` resolve via SourceKit USR to `S_h(s)` if shadowed — faithfully preserving Swift's dispatch semantics.

### 4.7 Generic Functions, Call Sites, and Specifications

```swift
//@ verify
//@ ensures \result == x.f()
func foo<T: P>(x: T) -> T.Q {
  return x.f()
}
```

Lowers to:

```dafny
method foo<T(!new), Q(==)>(w_T_P: P_W<T, Q>, x: T) returns (res: Q)
  ensures res == w_T_P.f(x)
{
  res := w_T_P.f(x);
}
```

And a call site `foo(x: 1)` lowers to:

```dafny
var r := foo(Int_P(), 1);
assert r == true; // unfolds Int_P().f(1) automatically in Z3
```

### 4.8 End-to-End Verified Example: `Comparable` and `minOf<T: Comparable>`

The following Dafny 4.11 lowering was verified directly (`4 verified, 0 errors, 0 dafny audit findings`):

```dafny
datatype Equatable_Raw<!Self(!new)> = Equatable_Raw(eq: (Self, Self) -> bool)
ghost predicate Equatable_Laws<Self(!new)>(w: Equatable_Raw<Self>) {
  (forall x: Self :: w.eq(x, x)) &&
  (forall x: Self, y: Self :: w.eq(x, y) ==> w.eq(y, x)) &&
  (forall x: Self, y: Self, z: Self :: w.eq(x, y) && w.eq(y, z) ==> w.eq(x, z))
}
type Equatable_W<!Self(!new)> = w: Equatable_Raw<Self> | Equatable_Laws(w) witness *

datatype Comparable_Raw<!Self(!new)> = Comparable_Raw(
  equatable: Equatable_W<Self>,
  lt: (Self, Self) -> bool
)
ghost predicate Comparable_Laws<Self(!new)>(w: Comparable_Raw<Self>) {
  (forall x: Self :: !w.lt(x, x)) &&
  (forall x: Self, y: Self :: w.lt(x, y) ==> !w.lt(y, x)) &&
  (forall x: Self, y: Self, z: Self :: w.lt(x, y) && w.lt(y, z) ==> w.lt(x, z)) &&
  (forall x: Self, y: Self :: !w.lt(x, y) && !w.lt(y, x) <==> w.equatable.eq(x, y))
}
type Comparable_W<!Self(!new)> = w: Comparable_Raw<Self> | Comparable_Laws(w) witness *

function Comparable_le<Self(!new)>(w: Comparable_W<Self>, a: Self, b: Self): bool {
  !w.lt(b, a)
}

function Int_Equatable(): Equatable_W<int> { Equatable_Raw((a: int, b: int) => a == b) }
function Int_Comparable(): Comparable_W<int> { Comparable_Raw(Int_Equatable(), (a: int, b: int) => a < b) }

function minOf<T(!new)>(w: Comparable_W<T>, a: T, b: T): T
  ensures Comparable_le(w, minOf(w, a, b), a)
  ensures Comparable_le(w, minOf(w, a, b), b)
  ensures w.equatable.eq(minOf(w, a, b), a) || w.equatable.eq(minOf(w, a, b), b)
{
  if w.lt(a, b) then a else b
}
```

Notice that `minOf` is verified **once** for all `Comparable` types (using `Comparable_Laws`), and calling `minOf(Int_Comparable(), 7, 3)` proves `== 3` automatically without extra lemmas.

---

## 5. Compiler Authority & Frontend Integration

Consistent with LemmaSwift's core rule ("never duplicate Swift's type checker or guess witnesses by name"), the frontend must obtain compiler-backed evidence for four things:

1. **Protocol declaration & requirement catalog (`nominals.swift`, `extract.swift`):**
   - Admit `//@ verify` on `protocol` declarations whose requirements all fall within Tier 1 (pure value-semantic functions, properties, initializers, `mutating` methods, throwing methods, non-recursive `associatedtype`s).
   - Reject `AnyObject`/class-bound protocols, actor-isolated protocols, and protocols with unsupported requirement shapes fail-closed.
   - Index each requirement by its SourceKit USR so calls to requirements (`P.f`) are cleanly distinguished from extension-only helpers (`P.h`).
2. **Conformance discovery & `swiftc` verification probes (`resolve.swift`):**
   - For every concrete conformance `T: P` (declared on `T` or via `extension T: P`) and conditional conformance `extension G: P where ...` in the verified module, synthesize `swiftc` probes to confirm:
     - `T` actually conforms to `P` in Swift's type checker;
     - the compiler-resolved concrete type for every `associatedtype Q` (`typealias __ProbeQ = T.Q`);
     - which local declaration (or protocol default implementation) satisfies each requirement USR.
   - Reject conformances satisfied by unverified/imported implementations unless explicitly declared `//@ extern` (and surfaced in `dafny audit`).
3. **Call-site witness synthesis (`expressions.swift`):**
   - At a call `foo(x: expr)` where `foo<T: P>` expects witness `w_T_P` and SourceKit reports substitution `T ↦ ConcreteType`:
     - If `ConcreteType` is an in-scope generic parameter `U` constrained by `P` (or a child protocol `D: P`), forward `w_U_P` (or project `D_as_P(w_U_D)`).
     - If `ConcreteType` is a concrete type with a known local/built-in witness, emit `ConcreteType_P()`.
     - If `ConcreteType` is a generic instantiation `Array<E>` with a known conditional conformance, recursively construct `Seq_P(witness(E, P))`.
     - Otherwise, **reject fail-closed** (never fabricate a witness or assume a conformance).
4. **Specifications (`spec.swift`, `resolve-specs.swift`):**
   - `SpecificationSource` already places helper functions in the real Swift generic scope (`func __lemma_check<T: P>(...)`), so `swiftc` natively typechecks `x.f()`, `T.g()`, and `T.Q` in `//@ requires` / `//@ ensures` and protocol-level `//@ law` clauses.

---

## 6. Explicit Non-Goals and Fail-Closed Boundaries

| Feature | Status | Rationale |
| --- | --- | --- |
| `any P` existentials (other than `any Error`) | **Out of scope** | Dafny has no first-class existential types; dynamic heterogeneous containers rarely belong in value-kernel proofs. |
| `some P` opaque return types | **Out of scope** | Hiding concrete return types requires existential return-type abstraction. *(Parameter sugar `func f(_ x: some P)` can trivially desugar to `<T: P>` once generic constraints work.)* |
| `AnyObject` / class-bound / actor protocols | **Out of scope** | Reference/heap aliasing outside LemmaSwift's Value-Semantics Core. |
| Recursive associated types (`Sequence.SubSequence: Sequence`) | **Out of scope** | Cannot be finitely lifted to Dafny type parameters. |
| Un-modeled imperative / side-effecting protocol requirements | **Out of scope (Tier 1)** | Dafny arrow types cannot hold `method`s; requires pure `function` or `function ... by method`. |
| Unverified / orphan cross-module conformances | **Rejected fail-closed** | Cannot verify laws or bodies without access to the conformance implementation or an explicit `//@ extern` contract. |
| Witness-table equality / `T.self` metatype reflection | **Out of scope** | Dafny function fields do not support `==`; runtime type reflection is unmodeled. |

---

## 7. Phased Implementation Roadmap & Open Questions

### Suggested Phases

- **Phase 0 — Built-in `Comparable` Generic Constraint (`T: Comparable`):**
  - Emit `Equatable_W` / `Comparable_W` on demand in `dafny-support.swift`.
  - Allow `T: Comparable` and `where T: Comparable` in `extract.swift` / `nominals.swift`, supplying witnesses for `Int`, fixed-width ints, `String` (`asciiNoCR`), and concrete `struct`/`enum`s with verified `static func <`.
  - *High immediate value:* unlocks verified generic sorting, binary search, clamping, and ordered data structures without yet needing full user-defined protocol parsing.
- **Phase 1 — User-Defined Pure Protocols (No Associated Types):**
  - Support `//@ verify protocol P` with pure `func`, `static func`, `var { get }`, `init`, `mutating func`, `throws`, single/multiple refinement (with flattened diamond witnesses), default implementations, and concrete conformances.
- **Phase 2 — Non-Recursive Associated Types & Protocol Laws:**
  - Lift acyclic `associatedtype` declarations and `where` constraints into witness type parameters; add `//@ law` (or universally quantified `//@ ensures`) lowering into `P_Laws` ghost predicates.
- **Phase 3 — Conditional Conformances & `some P` Parameter Sugar:**
  - Lower `extension G: P where T: P` to witness-constructor functions (`Seq_P(elem)`), and desugar `func f(_ x: some P)` to `<T: P>`.
- **Phase 4 (Optional / Re-evaluate later) — Imperative `method` Requirements:**
  - Revisit Dafny's `--type-system-refresh --general-traits=datatype` only if/when Dafny promotes general traits out of preview and resolves `dafny audit` warnings on abstract trait `ensures`, **and** real verification targets need non-pure protocol methods.

### Open Questions for Discussion

1. **Law syntax in Swift comments:** Should algebraic laws on a protocol be written as a new directive (e.g., `//@ law forall(x: Self, y: Self, z: Self, ...)`) on the `protocol` declaration, or as `//@ ensures` on protocol requirements + ghost `//@ lemma` requirements?
2. **Unified `Equatable` vs. fast-path `T(==)`:** Today `T: Equatable` lowers directly to Dafny `T(==)` (zero-overhead structural equality, rejecting custom `==`). Should `T: Equatable` keep its fast-path `T(==)` for synthesized structural equality and use `Equatable_W<T>` only for custom `Equatable` / `Comparable`, or unify both?
3. **Prioritization:** Does real-world verification demand **Phase 0 (`T: Comparable` + `where` clauses)** first, or **Phase 1 (user-defined domain protocols)** immediately?
4. **Looping conformance methods:** Is requiring `//@ pure` (lowered via `function ... by method`, which already works for pure loops) acceptable for protocol requirements, or are genuinely effectful/imperative requirements (like `print` or `random` in protocol conformances) needed?
