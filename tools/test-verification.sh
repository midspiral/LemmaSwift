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

inner_jobs="${LEMMASWIFT_INNER_JOBS:-4}"
work_list="$test_dir/work.tsv"
: > "$work_list"

verified() {
  printf 'verified\t%s\t\0' "$1" >> "$work_list"
}

rejected() {
  printf 'rejected\t%s\t%s\0' "$1" "$2" >> "$work_list"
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
verified untyped-throws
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
verified array-indices-removelast-swap
verified private-nested-inlinable-old
verified throwing-property
verified top-level-ifdef
verified pure-unreachable-fatalerror
verified arrayslice-zip-range-reversed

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
rejected array-removelast-empty-fail assertion
rejected array-swapat-oob-fail assertion
rejected top-level-ifdef-inactive-fail "no complete symbol"
rejected pure-reachable-fatalerror-fail assertion

export VERIFY_TOOLS_DIR="$tools_dir"
export VERIFY_TEST_DIR="$test_dir"
export VERIFY_LEMMASWIFT="${LEMMASWIFT:-}"

xargs -0 -P "$inner_jobs" -I {} bash -c '
  IFS=$'\''\t'\'' read -r kind fixture diagnostic <<< "$1"
  if [[ -n "$VERIFY_LEMMASWIFT" ]]; then
    cli=("$VERIFY_LEMMASWIFT")
  else
    cli=(swift run --package-path "$VERIFY_TOOLS_DIR" --quiet lemmaswift)
  fi
  out="$VERIFY_TEST_DIR/$fixture.stdout"
  err="$VERIFY_TEST_DIR/$fixture.stderr"
  if [[ "$kind" == "verified" ]]; then
    if ! "${cli[@]}" check "$VERIFY_TOOLS_DIR/fixtures/$fixture.swift" >"$out" 2>"$err"; then
      sed -n "1,100p" "$err" >&2
      echo "ERROR: $fixture did not verify" >&2
      printf "FAIL" > "$VERIFY_TEST_DIR/$fixture.fail"
      exit 0
    fi
    if ! grep -Fq "0 errors" "$out"; then
      echo "ERROR: $fixture did not report successful proof" >&2
      printf "FAIL" > "$VERIFY_TEST_DIR/$fixture.fail"
    fi
  else
    rej="$VERIFY_TEST_DIR/$fixture.rejected.dfy"
    if "${cli[@]}" check "$VERIFY_TOOLS_DIR/fixtures/$fixture.swift" --output "$rej" >"$out" 2>"$err"; then
      echo "ERROR: $fixture unexpectedly verified" >&2
      printf "FAIL" > "$VERIFY_TEST_DIR/$fixture.fail"
      exit 0
    fi
    if [[ -e "$rej" ]]; then
      echo "ERROR: $fixture published an unverified artifact" >&2
      printf "FAIL" > "$VERIFY_TEST_DIR/$fixture.fail"
      exit 0
    fi
    if [[ -s "$out" ]]; then
      echo "ERROR: $fixture published partial success output" >&2
      printf "FAIL" > "$VERIFY_TEST_DIR/$fixture.fail"
      exit 0
    fi
    if ! grep -Fiq "$diagnostic" "$err"; then
      sed -n "1,100p" "$err" >&2
      echo "ERROR: $fixture failed for an unexpected reason (expected $diagnostic)" >&2
      printf "FAIL" > "$VERIFY_TEST_DIR/$fixture.fail"
    fi
  fi
' _ {} < "$work_list"

failed_cases=( "$test_dir"/*.fail )
if [[ -e "${failed_cases[0]}" ]]; then
  fail "${#failed_cases[@]} verification fixture(s) failed"
fi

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
