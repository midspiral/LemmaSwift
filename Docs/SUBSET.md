# The verified subset

> Flat-frontend migration: the tables below describe the historical subset and
> migration target, not complete coverage in `tools/`. See the current
> [tools guide](../tools/README.md#basic-stored-structs) for the implemented basic
> struct subset and its explicit exclusions.

What `lemmaswift check` can prove today, and what it refuses. For *why* each translation is sound —
and where Swift and Dafny disagree — see [SEMANTIC_TRANSLATION.md](SEMANTIC_TRANSLATION.md). Everything outside this list is
rejected with a source location and a reason — the toolchain never approximates.

## Declarations

| verified | not yet |
|---|---|
| free functions, including the unconstrained generic form described below | authored initializer declarations as proof obligations |
| static and instance methods on verified structs and enums | generic methods and generic initializers |
| computed properties (instance) | `mutating`, `async`, `throws` |
| protocol requirements marked `//@ extern` | generic `//@ extern` declarations; anything owned by a class or actor (reference identity/isolation) |

A declaration is verified when it carries `//@ verify`. Without it a contract is documentation.

The detailed implemented/missing boundary is in
[DESIGN_GENERIC_FREE_FUNCTIONS.md](../DESIGN_GENERIC_FREE_FUNCTIONS.md). An admitted generic
declaration is an unconstrained verified free function such as
`func setAt<Element>(_ values: [Element], _ index: Int, _ value: Element) -> [Element]`. Every
type parameter must occur in a value parameter, which lets the generated Dafny companion call infer
it. The type parameter is otherwise opaque: code may move, store, return, append, or subscript its
values through already admitted containers, but may not compare them or apply scalar operators to
them. Generic constraints, parameter packs, generic `where` clauses, generic methods and
initializers, and generic extern contracts are rejected.
That rejection includes a method with no generic clause of its own when an enclosing nominal
supplies generic parameters. Class- and actor-owned callables are refused as well. A selected
callable in an extension is admitted only when the target is a same-module struct or enum known to
be non-generic; extensions of classes, actors, protocols, imported types, and otherwise unresolved
targets are refused because their owner semantics or implicit generic scope cannot be established
by the current model. The extension target must use the exact unqualified local name; a spelling
such as `Core.Counter` fails closed because `Core` may itself be a same-named nominal. Direct
static, concrete protocol requirements marked `//@ extern` remain the explicit supported trust
boundary.

Swift-source calls to admitted generic declarations are refused with
`semantic.generics.call-unsupported`. Raw syntax cannot prove that Swift selected the extracted
generic rather than an imported overload or a static member on an implicitly available Swift type;
module qualification does not remove that ambiguity. Generic helpers are therefore verified as
standalone declarations until the frontend carries compiler-resolved declaration identities.

Generic verification is also refused when any source file in the module contains an explicit
import. Imported types, overloads, and extensions are absent from Raw extraction and can change the
meaning of a helper's signature or body.

Generic verification is also refused when any source file in the module contains attribute syntax
or a freestanding declaration macro. SwiftParser preserves but does not expand macros, and syntax
alone cannot distinguish an ordinary attribute from an attached peer, member, extension,
accessor, or body macro. Such a macro could replace the generic body or add a same-module overload.
This module-wide rule is intentionally conservative until extraction runs after compiler macro
expansion.

Callable overload sets are also rejected whenever any selected or external declaration shares its
qualified name with another Swift callable, even when the competitor is unannotated. LemmaSwift
does not approximate Swift's type-directed overload ranking; every admitted call name has one
possible declaration.

Callable and user-type lookup follows actual Raw declaration parents and then file scope. The
complete extracted namespace participates, so an unannotated property, alias, type, or callable in
the scope Swift selects blocks an unrelated verified declaration instead of being pruned into a
different call. An extension of `Outer.Inner` searches `Outer.Inner` and file scope; it is not
lexically nested in `Outer`. Protocol requirements marked `//@ extern` must be explicitly qualified;
bare suffix fallback is refused because imports are not a complete Raw namespace.

[DESIGN_SWIFT_GENERICS.md](../DESIGN_SWIFT_GENERICS.md) defines the broader semantic target for
generic calls, constraints, conformance evidence, and generic owners; none of those later
capabilities is implied by the declaration-only support above.

## Types

| verified | not yet |
|---|---|
| `Bool`, and `Character` under the `grapheme` text profile | |
| `Int` (64-bit), `UInt8` | other widths, `Float`, `Double` |
| an opaque function-scoped type parameter in an admitted generic free function | generic nominal types |
| `[T]` for a verified `T` | tuples, closures |
| `Set<E>` and `[K: V]`/`Dictionary<K, V>` for a key `E`/`K` — a fixed scalar (`Bool`, `Int`, `UInt8`; `String` only under the `asciiNoCR` text profile), a container of keys, or a local struct or enum whose `Hashable` is the synthesized one — and verified `V`; see below | `String` keys under `utf8Bytes`, `unicodeNFC`, and `grapheme`; set/dictionary iteration |
| `T?` for a verified `T` | |
| structs whose stored properties are all verified types, including recursive carriers through admitted containers | classes |
| enums with marker conformances whose associated values are verified types; payload-free `Int`-, `UInt8`-, and (under a text profile that models equality) `String`-backed raw enums | other raw types; generic, indirect, and defaulted-payload enums |
| `String`, under a named text profile — see below | |

The staged design for expanding `Set` and `Dictionary` from fixed modeled scalar keys to concrete
and generic Swift `Hashable` evidence is [DESIGN_SWIFT_HASHABLE.md](../DESIGN_SWIFT_HASHABLE.md).
Its Stage 2 — local structs and enums as keys, on declaration-boundary evidence — is implemented;
the rest does not change the acceptance boundary in this table.

Recursive value carriers are supported through admitted containers, including `[Node]` and nested
forms such as `[[Node?]]`. LemmaSwift emits cycle-safe least predicates for every recursive
component that can reach a generated type restriction. In `swiftChecked`, those predicates bound
every descendant integer and array length. Mathematical mode adds no predicate to an integer-only
recursive value, but recursively retains restrictions unrelated to overflow, such as the
`asciiNoCR` text domain.
Self-recursive and mutually recursive structs may be split across Swift files in one configured
module.

### Array replacement is value reassignment

`array[index] = value` is admitted when `array` is a mutable plain local. The index must be an
`Int`, the value must have the array's element type, and LemmaSwift emits the range obligation
`0 <= index < array.count` before rebinding the local to Dafny's immutable sequence update
`array := array[index := value]`. This preserves Swift `Array` value semantics: aliases and input
parameters are not modified. Assignment through a property path or a nested subscript remains
outside the subset because it needs writeback to an owning value.

### Sets and dictionaries ride Dafny's native collections

Swift's `Set` and `Dictionary` are value types, and so are Dafny's `set` and `map` — so the
model is direct: mutation is value reassignment (`insert` is `s := s + {x}`, `remove` is
`s := s - {x}`, `d[k] = v` is `m := m[k := v]`, and `d[k] = nil` is Swift's key removal,
`m := m - {k}`), all restricted to a mutable plain local like `append`. `d[k]` is total and
returns the value's optional — Dafny reads it as a membership-guarded `Option`. `contains`,
`count`, `isEmpty`, and `.keys` are the admitted queries, in bodies and contracts alike, and
`contains` also works on arrays of faithfully comparable elements.

Three boundaries keep the model honest. Elements and keys must hash structurally, because Swift
keys collections on `Hashable` and Dafny on structural equality: the fixed scalars `Bool`, `Int`,
and `UInt8` qualify outright, as do the standard-library containers of keys, their synthesised
conformances being fixed. `String` qualifies only under `asciiNoCR`, the one profile whose
equality is native sequence equality — Swift hashes strings by canonical equivalence, which
`utf8Bytes` does not model at all, and which `unicodeNFC` and `grapheme` model through `NFC`
rather than through the `==` a Dafny `set` or `map` compares keys with, so two equivalent
spellings would be one Swift key and two Dafny keys; each of those three profiles refuses a
`String` key naming this reason. A local struct or enum qualifies exactly when the
module's own text shows its conformance is the synthesized one — it declares `Hashable` (a
payload-free enum needs no clause) and no conformance beyond `Equatable`, `Hashable`, `Sendable`,
`Codable`, `CaseIterable`, and an enum's raw type (the standard library gives `RawRepresentable`
its own `==` and `hash(into:)`, and a protocol extension can give any conformer one), declares no
`==`, `hash(into:)`, or `hashValue` in its body, in an extension of it or of an alias of it, in
an extension of `Equatable` or `Hashable`, or as a free function, sits in a module with no
attribute or declaration macro that syntax-only extraction cannot expand and importing nothing
beyond `Swift` and `Foundation`, and stores only keys. The same rule decides whether `==` on
the type is modelled structurally at all. Each
refusal names its reason. Dictionary literals need their type from context and take only
distinct literal keys, because Swift traps at runtime on a duplicated key and distinctness must
be decidable where the literal stands. And iteration (`for x in set`) is not yet admitted —
its sound model is nondeterministic choice, staged separately. A set is written through
Swift's array-literal conversion (`var s: Set<Int> = [1, 2]`; duplicates are harmless — both
languages keep one). Under `swiftChecked`, counts carry the same `Int` bounds sequence lengths
do, and growth asserts the count stays representable.

### Integer verification is profile-based

Every admitted Swift integer type is spelled as Dafny `int`. What the proof claims about that
value is selected once per configured module:

- `mathematical` is the default. Ordinary executable arithmetic is unbounded, integer values and
  sequence lengths acquire no generated range clauses, and overflow safety is not proved.
- `swiftChecked` carries the Swift bounds through parameters, results, sequence lengths and
  elements, optionals, struct fields, and mutable loop locals. Executable trapping arithmetic
  routes through a checked function whose precondition is the overflow obligation.

Configure `integerModel = "mathematical"` or `integerModel = "swiftChecked"` in a module's
`lemmaswift.toml` table. Specification arithmetic is mathematical in both profiles, so overflow
helpers never appear in author-written `requires`, `ensures`, invariants, proof steps, or decreases
clauses. Fixed-width bitwise operations retain their Swift bit-pattern semantics in both profiles.

Within either profile, `//@ type name nat` refines an `Int` parameter or `let`/`var` local to Dafny
`nat`, and `//@ type \result nat` refines the result. `int` is also accepted explicitly. The target
must be a real Swift `Int` binding; unknown targets, duplicate refinements, and refinements of
other Swift types are rejected. This is a verification type refinement, not a change to the Swift
declaration.

Division and remainder follow Swift, not Dafny. Dafny's `/` is Euclidean; Swift's truncates toward
zero, so `-7 / 2` is `-3` here and `-4` there. Mathematical mode uses `JSTruncDiv` and `JSRem`;
checked mode additionally proves the bounded Swift execution cannot divide by zero or overflow at
`Int.min / -1`.

### Strings are profiled, and say so

The overall text roadmap — the profile family and the ladder to wider kinds — is
[DESIGN_SWIFT_STRINGS.md](../DESIGN_SWIFT_STRINGS.md). A module selects its profile with
`textProfile` in `lemmaswift.toml`; four are implemented, and each one's versioned identity is
stamped into every generated proof header, recorded in the manifest, and part of the freshness
hash, so changing the profile makes existing proofs stale rather than silently re-meaning them.
The generated `dfyconfig.toml` pins Dafny's `unicode-char = true`, so the Dafny-side meaning of
one character — a Unicode scalar — is an explicit input rather than a default. Asking for a wider
profile (`textProfile = "unicode"`) is refused with the staging answer.

**`asciiNoCR`** (`ascii-no-cr-1`, the default) admits ASCII without carriage return. Dafny's
`string` compares scalar sequences and counts scalars; Swift's `String` compares canonical
equivalence and counts grapheme clusters. Those agree **exactly on ASCII with carriage return
excluded**, so every `String` parameter carries an obligation that each character is ASCII and
is not CR, which the caller must discharge. CR has to go specifically: `"\r\n"` is one Swift
`Character` and two Dafny `char`s while both scalars are ASCII, so admitting it would make
`s.count == |s|` false for a string the obligation accepted. Under the restriction as stated,
`.count` really is `|s|`, `==` is sequence equality, and `isEmpty`, concatenation with `+`, and
`hasPrefix`/`hasSuffix` are each exact — concatenation cannot merge grapheme clusters, since the
only ASCII merge is CR followed by LF, so `(a + b).count == a.count + b.count` is a theorem.

**`utf8Bytes`** (`utf8-bytes-1`) admits every Swift `String`, modelled as its Unicode scalar
sequence — exactly Dafny's `string` under the pin, so no obligation restricts the domain and no
caller premise is trusted. The claims it supports are the ones a scalar sequence determines:
`s.utf8.count` (a prelude `UTF8Length`, proved against Swift's runtime on adversarial fixtures),
`s.unicodeScalars.count` (`|s|`), `isEmpty`, and concatenation, whose byte and scalar counts are
proved additive. It refuses what a scalar sequence does not determine: `==` and `!=` on strings
and `contains` on `[String]` (canonical equivalence), `Set<String>` and `[String: V]` (Swift
hashes and looks up by canonical equivalence), `.count` (grapheme clusters), and
`hasPrefix`/`hasSuffix` (decided by canonical equivalence in Swift) — each refusal names the
view counts as the admitted alternative. The two view counts are also admitted under
`asciiNoCR`, where both are `|s|`.

**`unicodeNFC`** (`unicode-nfc-1+ucd16.0.0-…`) is `utf8Bytes` plus Swift's `==`: canonical
equivalence, modelled as equality of NFC normal forms. Normalization is a trusted, versioned
summary — the toolchain's own UAX #15 implementation over Unicode 16.0.0 tables, checked against
the standard's `NormalizationTest.txt` and against Swift's `==` on that corpus — and Dafny sees
it as an opaque `NFC` whose axioms are the properties of canonical equivalence plus the normal
form of every literal the module spells. `==`/`!=` on two strings are admitted; counts, `isEmpty`,
and `+` are as under `utf8Bytes`, with concatenation also carrying normalization's congruence.
Still refused: `.count`, `hasPrefix`/`hasSuffix` (Swift decides them Character by Character,
which needs segmentation), `Set<String>`, `[String: V]`, and structural `==` over containers of
strings. The proof header names the trust and the exact tables.

**`grapheme`** (`grapheme-1+ucd16.0.0-…+seg16.0.0..17.0.0-…`) is `unicodeNFC` plus segmentation, through a second
trusted summary — the toolchain's UAX #29 implementation, checked against each supported Unicode
version's `GraphemeBreakTest.txt` and against the host Swift's own `Character` segmentation, which
must match one of them; a literal is spelled only when every supported version segments it alike.
That host check is a gate in the toolchain's test suite, not something `check` enforces when the
profile is selected, and it currently fails on Swift 6.3.3, whose segmentation matches neither
Unicode 16.0.0 nor 17.0.0 on the whole corpus — so a `grapheme` proof's cluster claims are
faithful on a runtime whose segmentation matches one of the carried versions, and the support
policy for other hosts is an open decision recorded in
[DESIGN_SWIFT_STRINGS.md §12](../DESIGN_SWIFT_STRINGS.md). `.count` is the
number of extended grapheme clusters; `Character` is a type — one cluster, a literal is admitted
when it is exactly one, and `==` on Characters is canonical equivalence; `hasPrefix`/`hasSuffix`
compare Characters, as Swift does, so `"x\u{300}\u{301}".hasPrefix("x\u{300}")` is provably
false. Count is **not** additive across concatenation and Dafny refutes any claim that it is.
The cluster APIs are admitted here and nowhere else: `s.first`/`s.last` (`Character?`),
`Array(s)` (`[Character]`), `String(c)`, `s.prefix(n)`/`s.dropFirst(n)`/`s.dropLast(n)` (whole
Characters, typed `String`; a negative count is a proof obligation, a larger one clamps),
`s.contains(c)` for a Character, and `for c in s`. String-keyed collections and `String.Index`
remain outside.

**Interpolation** is admitted under every profile for `Int`, `UInt8`, `Bool`, `String`, and
(under `grapheme`) `Character` values: the frontend decodes each text segment through
swift-syntax's own decoder, integers render through a Dafny `IntToString` proved to produce
decimal ASCII, Booleans as `true`/`false`, and the pieces concatenate under the profile's rule.
Any other interpolated type is refused. **String-backed raw enums** are admitted under every
profile that models `==`: raw values are literals or the case name, must lie in the domain, and
`E(rawValue:)` compares by the profile's equality — canonical equivalence under `unicodeNFC` and
`grapheme`, so a decomposed spelling reconstructs a case declared with the composed one.

String literals decode through swift-syntax's own representation of the parsed program —
escape sequences (`\n`, `\t`, `\"`, `\\`, `\u{...}` — in contracts too), raw `#"..."#` delimiters, and multiline
`"""` forms all yield exactly the value Swift's compiler sees — and are admitted when that
decoded value lies in the profile's domain: `\u{E9}` and `\r` are refused under `asciiNoCR`
where a bare é or CR would be, and admitted under `utf8Bytes`, where the backend spells each
scalar back as one `\U{...}` escape. Under `swiftChecked`, a concatenation carries the
obligation that its combined length — bytes under `utf8Bytes`, characters under `asciiNoCR` —
fits Swift's `Int`. String ordering and `String.Index` remain outside in every profile.

## Statements

| verified | not yet |
|---|---|
| `let` / `var` bindings, reassignment | `defer`, labelled break/continue |
| `if` / `else` | `else if`, refused as `semantic.if.else-if`; `repeat` |
| exhaustive enum `switch`, including immutable associated-value bindings, payload-free grouped cases, `_`, and `default` | grouped payload bindings, mutable/value patterns, `where`, `fallthrough` |
| early `return`, `guard` | `throw`, `try` |
| `while`, with `//@ invariant` and `//@ decreases` | |
| `for x in a..<b`, `for x in a...b`, `for x in sequence`, and `for c in string` under `grapheme` | `for` over a set or dictionary; `for` over anything else |
| `array.append(value)`, `array[index] = value`, `set.insert(x)`/`set.remove(x)`, `dict[k] = v`, and `dict[k] = nil` on a mutable plain local | collection mutation through a property path or nested subscript; other array mutation |

An `else if` chain is refused rather than lowered, because the `else` of one `if` would have to
carry another `if` as an expression. Write the same control flow either as consecutive `if`
statements when every branch returns, or as a nested `else { if … }`; both are admitted and prove
the same thing.

A `for` loop terminates by its range, so it takes no `//@ decreases`; writing one is an error
rather than being ignored. A closed range `a...b` carries an extra obligation that `a <= b`,
because Swift traps there while the lowered Dafny — `for i := a to b + 1` — would not.
In a `for x in sequence`, the index is generated and cannot be named in an invariant; walk
`0..<sequence.count` when the invariant needs to mention progress.

In `swiftChecked`, LemmaSwift automatically emits the invariants needed to keep mutable locals
inside their Swift types across a loop. Mathematical mode omits those range invariants. In both
profiles, authors still write `//@ invariant` for algorithm-specific facts connecting progress,
inputs, and result.

Loop clauses can be written immediately before the loop or as the uninterrupted prefix inside its
body, and clauses from both placements compose. At a nested-loop overlap, comments before the
first inner loop belong to the enclosing loop; put the inner clauses inside the inner body. This
matches LemmaScript's attachment rule. The same enclosing-construct precedence makes a
function-body-prefix `decreases` recursive rather than a clause on a first-statement loop.

Top-level `&&` in a `requires`, `ensures`, or invariant expression becomes separate ordered Dafny
clauses. Conjunctions nested inside implication, quantification, disjunction, or negation are not
split.

An expression-convertible body is emitted as a Dafny `function`. A statement-shaped body normally
becomes a `method`; a value-returning method can be called as a whole local initializer,
assignment, or return, and its callers become methods as needed. A nested method call is rejected
rather than reordered. If the declaration carries `//@ pure`, a statement-shaped implementation
instead becomes `function ... by method`, so it remains callable in specifications. Its logical
body is a generated delegation to a bodyless `<name>_pure` slot function; the definition of that
slot is written as an addition below its declaration in the proof file, and `check` reports every
slot still bodyless as one worklist — function, proof line, owning Swift source — before invoking
Dafny. Author-written pure-function postconditions are emitted on a deterministic
`<name>_ensures` companion lemma, following LemmaScript.

Generic support does not fill that logical slot. An imperative `setAt<Element>` or
`removeAt<Element>` can now be represented once instead of being specialized per element type,
but its `<name>_pure` slot still has to be defined in the additions-only proof file.

In both integer profiles, `append` emits direct Dafny sequence concatenation. Mathematical mode
has no `Int.max` length obligation. In `swiftChecked`, a generated assertion immediately before
the assignment requires the new length to fit Swift `Int`.

## Expressions

Arithmetic (`+ - * / %`, unary `-`), bitwise AND (`&`), left shift (`<<`), comparison, `&&`,
`||`, `!`, calls to verified functions, sequence `count`/`length` and subscripting, struct field
reads, instance dispatch, implicit-`self` stored/computed property reads, raw-enum `.rawValue` and
synthesized failable `Enum(rawValue:)` construction (integer and String raw types), string
literals in every Swift spelling (escaped, raw, multiline, interpolated) and `Character` literals,
the text operations the module's text profile admits (equality, view counts, `.count`, `isEmpty`,
`+`, affix queries, cluster APIs — see *Strings are profiled*), and set/dictionary literals,
lookup, `contains`, `count`, `isEmpty`, and `.keys`. Calls to generic verified functions and
source-level explicit generic specialization remain outside the body subset. Decimal integer
literals may use Swift-style `_` separators.

Parameters and locals shadow implicit `self` members. Method and property spellings remain
distinct: `value.method` and `value.property()` are refused rather than reinterpreted as calls.

When an expression of type `T` appears in a contextual `T?` position, LemmaSwift models Swift's
implicit optional promotion as `Some(value)`. Promotion through nested optional layers is
preserved, `nil` is `None`, and an already-optional expression is not wrapped again.

Equality on an unconstrained type parameter is refused. Swift equality may come from a custom
`Equatable` implementation, while bare Dafny equality would be structural; treating the two as
the same would prove a different program.

The static bounds `Int.min`, `Int.max`, `UInt8.min`, and `UInt8.max` are admitted in both
executable expressions and specifications. Each keeps the type named by its receiver; it is not
an untyped literal inferred from context.

The direct signed-minimum spelling `-9223372036854775808`, including valid underscore grouping,
is recognized as one literal and is not treated as runtime negation. Parenthesizing its positive
magnitude as `-(9223372036854775808)` remains outside the subset, matching Swift's rejection.

Bitwise operations use the integer type's fixed-width bit pattern, including signed two's
complement conversion. Left shift currently admits only `0 <= amount < bitWidth`; proving that
bound is an explicit obligation. Swift also defines negative and oversized shifts, but those
ranges remain outside this verified subset.

Subscripting is checked: an out-of-range index is a proof obligation, matching Swift's trap.

The conditional `condition ? thenValue : elseValue` is supported in bodies and specifications
alike and becomes Dafny's `if condition then thenValue else elseValue`; the condition must be
Bool and both branches must have one type.

Calling a struct's memberwise initializer is structural construction and is verified — whether it
is the compiler-synthesised one or a hand-written initializer whose body is exactly the memberwise
assignments: every stored property set once from the parameter labelled after it, and nothing
else, with the same declared parameter types. That hand-written form is what makes a verified
struct constructible from other Swift modules, since the synthesised initializer is `internal`.
Any other initializer that could own the construction call — including an overload that accepts
the field labels after defaulted or variadic parameters are omitted — refuses constructor calls
instead. LemmaSwift deliberately proves structural dispatch from the complete initializer set
rather than recreating Swift's type-directed overload ranking. Extension initializers whose
parameter shape cannot accept the field-label call do not affect construction.

### Enums and switches

A reachable enum becomes a Dafny datatype with one constructor per Swift case. Payload-free cases
become nullary constructors; associated values become positional constructor fields and may use
any otherwise verified, non-`Void` type. In `swiftChecked`, a generated constructor-sensitive
validity predicate carries integer, sequence-length, text, and nested-datatype restrictions through
the enum boundary.

Case values may be written contextually (`.value(input)`) when an expected enum type is available,
or with their type (`Event.value(input)`). Constructor arity, argument labels, and payload types
must match the declaration. Specifications use the qualified spelling and, because the current
specification call grammar is positional, can construct only cases whose external payload labels
are `_`. Enum equality is structural only when every payload type has faithful structural
equality; a custom `==` is refused under the same rule as a struct.

A payload-free enum may declare `Int`, `UInt8`, or `String` as the first inherited type, followed
by any supported marker conformances. For an integer raw type, explicit raw values must be decimal
integer literals; a directly prefixed minus and Swift `_` digit separators are accepted. Omitted
values use Swift's integer rule: the first is zero and each later omitted value is one greater
than the preceding case. Resolution rejects duplicates, `Int` overflow, and values outside
`UInt8`. For `String`, explicit raw values are string literals and an omitted value is the case
name, as in Swift; each value must lie in the module's text profile domain, duplicates are judged
by scalar sequence (as Swift's compiler judges literals), and the raw type is admitted only under
a profile that models `==` — `asciiNoCR`, `unicodeNFC`, and `grapheme`, not `utf8Bytes`. Either
way the enum stays a finite Dafny datatype rather than becoming an arbitrary integer or string,
so ordinary enum equality and exhaustive switches keep their existing meaning.

For such an enum, `value.rawValue` lowers to a total match from constructors to their resolved
values. `Enum(rawValue: value)` lowers to a finite lookup returning `Enum?`, with `None` for every
value not assigned to a case; for a String raw type the lookup compares by the profile's equality,
so under `unicodeNFC` and `grapheme` a decomposed spelling reconstructs a case declared with the
composed one. Swift bodies must spell the `rawValue:` label; specifications use the positional
dialect spelling `Enum(value)`, as they do for every labeled Swift call.

A verified `switch` must have an enum subject. Without `default`, every declared case must appear
exactly once. Payloads can be bound with `case let .value(x)` or `case .value(let x)`, labels may be
spelled in the pattern, and `_` ignores a payload position. Bindings are immutable and scoped to
their arm. Grouped payload-free cases lower to equivalent constructor arms, while a grouped case
that carries payloads is refused because Dafny cannot bind one name across disjunctive constructor
patterns. A `default` arm also makes the match exhaustive. Unknown, duplicate, mislabeled,
wrong-arity, and missing cases are source-located errors.

`Character`, floating-point and other integer raw types, hexadecimal/binary literals, computed
raw-value expressions, and `String` raw values under `utf8Bytes` remain outside raw-enum support.
Raw enums with associated values
are refused. Generic, indirect, recursive, defaulted-payload, inout-payload, and variadic-payload
enums also remain outside the subset. Mutable bindings, literal/value patterns, `where` clauses,
and `fallthrough` are rejected rather than approximated.

## Contracts

Written in the specification dialect, not in Swift:

- `//@ requires`, `//@ ensures`, `\result`
- declaration-level `//@ decreases` for recursion
- `==>` (implies) and `<==>` (iff), both right-associative
- `===` / `!==`, with `==` / `!=` as aliases that normalize to the same operators
- `forall(binder, body)` and `exists(binder, body)` over `int`
- typed binders such as `forall(index: nat, body)` and `exists(value: int, body)`
- `nil` and `undefined` both mean absence
- `.count` and `.length` both mean sequence length
- calls are positional — the dialect is shared with LemmaScript, which has no argument labels,
  so `matches(x, x)` names the Swift function `matches(_:to:)` and each argument's label is read
  from the declaration; a written label gets a diagnostic saying so
- decimal integer literals may use Swift-style separators, such as `100_000_000`
- string literals are ordinary single-line `"..."` forms with the escape subset `\n`, `\r`,
  `\t`, `\"`, `\\`, and `\u{...}`, decoded as Swift's compiler decodes them; the decoded value
  must lie in the module's text profile domain, exactly as a body literal must. Raw `#"..."#`
  delimiters, multiline `"""` forms, and `\(...)` interpolation are body syntax only
- comparisons do not chain: `a == b < c` is rejected, `a == (b < c)` is not

Declaration contracts, flags, and type refinements may be immediately above a declaration or at
the uninterrupted beginning of its body. The two placements compose; neither is a migration-only
dialect.

## Trust

`//@ extern` marks a declaration as trusted: its contract is emitted as a Dafny axiom, so callers
must discharge its preconditions while nothing checks that the implementation honours what it
promises. Its owning generated artifact lists the trusted declaration in its header, and the
manifest records dependencies from callers in other source files.

Generic extern declarations are not admitted. An opaque type parameter cannot carry the concrete
Swift type-validity obligations needed at a trusted boundary, and there is no body to recover
those facts from.

`//@ assume` is the other place a proof asserts without checking, and is emitted as
`assume {:axiom}` so the choice is explicit.
