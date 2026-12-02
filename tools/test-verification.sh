#!/usr/bin/env bash
set -euo pipefail

tools_dir="$(cd "$(dirname "$0")" && pwd)"
command -v dafny >/dev/null || { echo "ERROR: verification fixtures require Dafny" >&2; exit 1; }
if [[ -n "${LEMMASWIFT:-}" ]]; then
  cli=("$LEMMASWIFT")
else
  cli=(swift run --package-path "$tools_dir" --quiet lemmaswift)
fi
test_dir="$(mktemp -d "${TMPDIR:-/tmp}/lemmaswift-verification.XXXXXX")"
trap 'rm -r "$test_dir"' EXIT

fail() {
  echo "ERROR: $1" >&2
  exit 1
}

verified() {
  local fixture="$1"
  if ! "${cli[@]}" check "$tools_dir/fixtures/$fixture.swift" >"$test_dir/stdout" 2>"$test_dir/stderr"; then
    sed -n '1,100p' "$test_dir/stderr" >&2
    fail "$fixture did not verify"
  fi
  grep -Fq "0 errors" "$test_dir/stdout" || fail "$fixture did not report successful proof"
}

rejected() {
  local fixture="$1" diagnostic="$2"
  if "${cli[@]}" check "$tools_dir/fixtures/$fixture.swift" --output "$test_dir/rejected.dfy" \
    >"$test_dir/stdout" 2>"$test_dir/stderr"; then
    fail "$fixture unexpectedly verified"
  fi
  [[ ! -e "$test_dir/rejected.dfy" ]] || fail "$fixture published an unverified artifact"
  [[ ! -s "$test_dir/stdout" ]] || fail "$fixture published partial success output"
  if ! grep -Fiq "$diagnostic" "$test_dir/stderr"; then
    sed -n '1,100p' "$test_dir/stderr" >&2
    fail "$fixture failed for an unexpected reason (expected $diagnostic)"
  fi
}

verified contracts
verified generic-collections
verified generic-forwarding
verified generic-name-shadowing
verified escaped-generic-names
verified short-circuit
verified shadowing
verified int-min
verified division
verified escaped-result-parameter
verified escaped-result-local
verified specification-dialect
verified naming-collisions
verified structs
verified enums
verified recursive-nominals
verified optionals
verified contains
verified all-satisfy
verified string-frontend
verified value-core
verified throws-result
verified uint8
verified where-clauses
verified mutating-old
verified collection-mutations
verified assert-and-slices
verified verified-init
verified fixed-ints-ranges-constants
verified bitwise-shifts
verified foundation-data
verified brownfield-idioms
verified raw-value-enums
verified switch-fallthrough-and-class-nested
verified string-dropfirst-and-branching-init
verified extern-static-let-and-conformances
verified custom-operators-and-minmax

rejected bad-postcondition postcondition
rejected overflow assertion
rejected bounds-failure assertion
rejected precondition-failure precondition
rejected ignored-value "Unsupported expression statement"
rejected invalid-spec "invalid Swift syntax"
rejected orphan-spec "orphan specification"
rejected body-postcondition-failure postcondition
rejected naming-collision postcondition
rejected struct-false-contract postcondition
rejected enum-false-contract postcondition
rejected enum-contract-false postcondition
rejected recursive-no-base "no instances of datatype"
rejected recursive-nondecreasing "cannot prove termination"
rejected recursive-false-contract postcondition
rejected optional-false-contract postcondition
rejected optional-fallback-failure assertion
rejected optional-unwrap-failure destructor
rejected source-invalid-unselected "cannot find 'missingOriginalName'"
rejected specification-missing-name "Missing compiler type"
rejected specification-wrong-type "cannot convert return expression"
rejected untyped-throws "untyped 'throws' is unsupported"
rejected uint8-overflow assertion
rejected where-clause-unsupported "Equatable/Hashable where requirements"
rejected mutating-old-false postcondition
rejected old-in-nonmutating "\\old(...)"
rejected collection-mutations-false postcondition
rejected assert-failure assertion
rejected slice-raw-index-rejected "Only integer Array subscripts"
rejected verified-init-false postcondition
rejected fixed-int-overflow assertion
rejected range-inverted-failure assertion
rejected bitwise-shift-oob assertion
rejected data-slice-index-bug assertion
rejected random-empty-range-failure assertion
rejected extern-precondition-failure precondition
rejected extern-trapping-arg-rejected "Ignored extern diagnostic argument"
rejected extern-never-reachable precondition
rejected raw-value-enum-false postcondition
rejected switch-fallthrough-false postcondition
rejected string-dropfirst-negative-arg assertion
rejected verify-stored-static-let-rejected "verified computed properties require a single typed getter"
rejected custom-operators-false assertion

# These are translatable Swift programs, not frontend refusals. `gen` emits
# them; only `check` invokes Dafny and rejects the datatype/proof obligations.
for fixture in recursive-no-base recursive-nondecreasing recursive-false-contract optional-false-contract optional-fallback-failure optional-unwrap-failure; do
  "${cli[@]}" gen "$tools_dir/fixtures/$fixture.swift" --output "$test_dir/$fixture.dfy"
done

# Emission is reproducible even though each compiler session uses a fresh file.
"${cli[@]}" gen "$tools_dir/fixtures/contracts.swift" >"$test_dir/first.dfy"
"${cli[@]}" gen "$tools_dir/fixtures/contracts.swift" >"$test_dir/second.dfy"
cmp -s "$test_dir/first.dfy" "$test_dir/second.dfy" || fail "Dafny output is nondeterministic"
"${cli[@]}" gen "$tools_dir/fixtures/specification-dialect.swift" >"$test_dir/quantified-first.dfy"
"${cli[@]}" gen "$tools_dir/fixtures/specification-dialect.swift" >"$test_dir/quantified-second.dfy"
cmp -s "$test_dir/quantified-first.dfy" "$test_dir/quantified-second.dfy" || fail "Quantified Dafny output is nondeterministic"
"${cli[@]}" gen "$tools_dir/fixtures/naming-collisions.swift" >"$test_dir/names-first.dfy"
"${cli[@]}" gen "$tools_dir/fixtures/naming-collisions.swift" >"$test_dir/names-second.dfy"
cmp -s "$test_dir/names-first.dfy" "$test_dir/names-second.dfy" || fail "Collision-safe names depend on compiler temporary paths"
"${cli[@]}" gen "$tools_dir/fixtures/structs.swift" >"$test_dir/structs-first.dfy"
"${cli[@]}" gen "$tools_dir/fixtures/structs.swift" >"$test_dir/structs-second.dfy"
cmp -s "$test_dir/structs-first.dfy" "$test_dir/structs-second.dfy" || fail "Record emission depends on compiler temporary paths"
"${cli[@]}" gen "$tools_dir/fixtures/enums.swift" >"$test_dir/enums-first.dfy"
"${cli[@]}" gen "$tools_dir/fixtures/enums.swift" >"$test_dir/enums-second.dfy"
cmp -s "$test_dir/enums-first.dfy" "$test_dir/enums-second.dfy" || fail "Enum emission depends on compiler temporary paths"
"${cli[@]}" gen "$tools_dir/fixtures/recursive-nominals.swift" >"$test_dir/recursive-first.dfy"
"${cli[@]}" gen "$tools_dir/fixtures/recursive-nominals.swift" >"$test_dir/recursive-second.dfy"
cmp -s "$test_dir/recursive-first.dfy" "$test_dir/recursive-second.dfy" || fail "Recursive datatype emission depends on compiler temporary paths"
"${cli[@]}" gen "$tools_dir/fixtures/optionals.swift" >"$test_dir/optional-first.dfy"
"${cli[@]}" gen "$tools_dir/fixtures/optionals.swift" >"$test_dir/optional-second.dfy"
cmp -s "$test_dir/optional-first.dfy" "$test_dir/optional-second.dfy" || fail "Optional emission depends on compiler temporary paths"
dafny verify --verification-time-limit 30 "$test_dir/first.dfy" >"$test_dir/direct-proof"
grep -Fq "0 errors" "$test_dir/direct-proof" || fail "standalone generated Dafny failed"

# Successful check publishes an artifact; an existing proof file is preserved.
"${cli[@]}" check "$tools_dir/fixtures/contracts.swift" --output "$test_dir/checked.dfy" >"$test_dir/stdout"
cmp -s "$test_dir/first.dfy" "$test_dir/checked.dfy" || fail "checked artifact differs from gen"
cp "$tools_dir/fixtures/contracts.swift" "$test_dir/existing.dfy"
for action in gen check; do
  if "${cli[@]}" "$action" "$tools_dir/fixtures/contracts.swift" --output "$test_dir/existing.dfy" \
    >"$test_dir/stdout" 2>"$test_dir/stderr"; then
    fail "existing proof file was overwritten"
  fi
  [[ ! -s "$test_dir/stdout" ]] || fail "$action published partial success output"
  grep -Fq "Output already exists" "$test_dir/stderr" || fail "overwrite protection lost its diagnostic"
done
cmp -s "$tools_dir/fixtures/contracts.swift" "$test_dir/existing.dfy" || fail "proof additions were lost"

echo "Verification fixtures passed: 21 positive, 26 negative, reproducible emission and proof-file preservation."
