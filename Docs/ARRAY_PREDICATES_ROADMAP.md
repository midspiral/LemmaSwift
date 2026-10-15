# Array predicate support and roadmap

The first slice is deliberately small: `Array<Int>.contains(where:)` with a
total Boolean predicate in an ordinary, non-generic `//@ verify` free function.
The [current subset](SUBSET.md#simple-array-contains-predicates) is the acceptance
boundary. The later slices below are proposals, not supported APIs.

[PR #84](https://github.com/midspiral/LemmaSwift/pull/84) remains unchanged as a
broader reference implementation. It is not the implementation or acceptance
boundary for this slice. [Issue #31](https://github.com/midspiral/LemmaSwift/issues/31)
tracks the broader collection work.

## First slice: simple `contains` predicates

```swift
//@ verify
func hasInRange(_ values: [Int], _ lower: Int, _ upper: Int) -> Bool {
  values.contains { value in value >= lower && value <= upper }
}
```

The receiver must be a direct, immutable `[Int]` function parameter. The closure
has one untyped named parameter and one Boolean expression, optionally preceded by
`return`. The predicate can use:

- The element parameter and immutable, non-`inout` `Int` / `Bool` parameters of
  the enclosing function.
- Integer literals, including negative literals; Boolean literals.
- Integer comparisons (`==`, `!=`, `<`, `<=`, `>`, `>=`), Boolean equality,
  and Boolean `!`, `&&`, `||`.

Swift must identify the standard-library operation, each binding, each type,
and each operator. Source spellings alone are insufficient. The closure
parameter is substituted by compiler identity, preserving shadowing.

This slice excludes `$0`, local captures, capture lists, arithmetic, indexing,
helper calls, mutation, optional/record/generic elements, and enclosing
`//@ pure` functions. Other collection callbacks remain unsupported.

The translation uses the existing quantifier IR, conceptually:

```dafny
exists i: int :: 0 <= i < |values| &&
  values[i] >= lower && values[i] <= upper
```

Every admitted predicate terminates without trapping or changing state, so
Swift's early exit cannot change the result or observable behavior. This is
why an existential suffices. It is not a general callback or closure model.

Validation must include empty/matching/nonmatching arrays, captures and
shadowing, custom-overload refusal, unsupported predicates, false contracts,
and agreement between Swift execution and Dafny proofs.

## Later slices, each in a separate PR

1. **`allSatisfy`:** reuse the same total predicate boundary with a bounded
   universal quantifier. Check the empty-array result explicitly.
2. **`map`:** select a small total transformation subset and define sequence
   length and element correspondence. Do not introduce general callbacks just
   to share a framework with queries.
3. **`filter`:** preserve input order and duplicates. Membership alone is not
   an adequate model; test repeated equal values and interleaved matches.
4. **`firstIndex`:** model the optional index, prove it is valid and the first
   match, confirm the compiler-selected `Array.Index` alias, and preserve the
   relationship to the original receiver when copies or local bindings become
   admissible.
5. **Richer predicates:** add captures, element types, shorthand parameters,
   and helper calls separately when a concrete consumer needs them. Helper
   calls need compiler-selected contracts and termination handling.
6. **Potentially trapping predicates:** prove safety only where Swift reaches
   the callback. For an early-exit query this requires reasoning about the
   reached prefix, including short-circuit branches inside the predicate.
7. **`reduce`, last:** define the accumulator at each iteration and prove each
   step safe using the preceding accumulator. Add it for a concrete use case
   after the simpler sequence operations have established their boundaries.

These are useful slices, not a commitment to a single release order. Each PR
should state its accepted syntax, semantic model, refusal cases, and runtime /
proof evidence before broadening the subset.

For example, `values.contains { value in 10 / value > 0 }` cannot simply become
an unrestricted existential: Swift may stop before a zero or trap when it
reaches one. Neither assuming callback safety nor requiring safety on elements
Swift never visits is the intended model. Keep such predicates rejected until
the reached-prefix obligations are implemented and tested.
