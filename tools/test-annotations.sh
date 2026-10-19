#!/usr/bin/env bash
set -euo pipefail

tools_dir="$(cd "$(dirname "$0")" && pwd)"
fixture_dir="$(mktemp -d "${TMPDIR:-/tmp}/lemmaswift-annotations.XXXXXX")"
trap 'rm -r "$fixture_dir"' EXIT
if [[ -n "${LEMMASWIFT:-}" ]]; then
  cli=("$LEMMASWIFT")
else
  cli=(swift run --package-path "$tools_dir" --quiet lemmaswift)
fi

# Inspect and strictly typecheck the actual generated helper source.
"$tools_dir/run-swift-test.sh" specification-helper-tests.swift -- \
  "$tools_dir/fixtures/specification-helper-warnings.swift" "$fixture_dir"
"${cli[@]}" check "$tools_dir/fixtures/specification-helper-warnings.swift" --output "$fixture_dir/helper-warnings.dfy"
if grep -Fq "__lemma_" "$fixture_dir/helper-warnings.dfy"; then
  echo "ERROR: specification helper marker leaked into Dafny" >&2
  exit 1
fi

"${cli[@]}" extract "$tools_dir/fixtures/annotations.swift" >"$fixture_dir/annotations.json"
jq -e '.functions | length == 1 and .[0].name == "sum"
  and (.[0].contracts | map(.kind)) == ["pure", "requires", "verify", "type", "type", "ensures"]' \
  "$fixture_dir/annotations.json" >/dev/null

expect_failure() {
  local diagnostic="$1"
  shift
  if "${cli[@]}" "$@" >"$fixture_dir/output" 2>"$fixture_dir/error"; then
    echo "ERROR: invalid annotation or specification was accepted: $*" >&2
    exit 1
  fi
  grep -Fq "$diagnostic" "$fixture_dir/error" || { cat "$fixture_dir/error" >&2; exit 1; }
}
expect_failure "orphan specification" extract "$tools_dir/fixtures/annotation-detached.swift"
expect_failure "duplicate //@ pure" extract "$tools_dir/fixtures/annotation-duplicate.swift"
expect_failure "Selected declaration is not yet supported" extract "$tools_dir/fixtures/annotation-unsupported-selection.swift"
expect_failure "error:" gen "$tools_dir/fixtures/specification-invalid-iff.swift"
"${cli[@]}" check "$tools_dir/fixtures/specification-dialect.swift"
"${cli[@]}" check "$tools_dir/fixtures/quantifier-helpers.swift" --output "$fixture_dir/quantifiers.dfy"
# Every generated helper keeps its distinct logical kind and domain. The Swift
# fixture also covers non-ASCII source, nested shadowing, and a lookalike name.
for kind in forall exists; do
  for domain in int nat; do
    grep -Eq "$kind q[0-9]+: $domain" "$fixture_dir/quantifiers.dfy" || {
      echo "ERROR: lost $kind/$domain quantifier semantics" >&2
      exit 1
    }
  done
done
expect_failure "postcondition" check "$tools_dir/fixtures/quantifier-false.swift"
echo "Annotation placement and specification dialect fixtures passed."
