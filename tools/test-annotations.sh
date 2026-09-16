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
    grep -Fq "$kind lemmaQuantifier0: $domain" "$fixture_dir/quantifiers.dfy" || {
      echo "ERROR: lost $kind/$domain quantifier semantics" >&2
      exit 1
    }
  done
done
expect_failure "postcondition" check "$tools_dir/fixtures/quantifier-false.swift"
echo "Annotation placement and specification dialect fixtures passed."
