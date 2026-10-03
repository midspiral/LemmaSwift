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
swift_binary="$(xcrun --find swiftc)"
swift_lib="$(dirname "$(dirname "$swift_binary")")/lib"
swift_host="$swift_lib/swift/host"
swift build --package-path "$tools_dir" >/dev/null
bin_dir="$(swift build --package-path "$tools_dir" --show-bin-path)"
bundle_accessor="$bin_dir/LemmaSwiftTools.build/DerivedSources/resource_bundle_accessor.swift"
sources=()
for source in "$tools_dir"/src/*.swift; do
  [[ "$source" == "$tools_dir/src/cli.swift" ]] || sources+=("$source")
done
"$swift_binary" -sdk "$(xcrun --show-sdk-path)" -swift-version 6 -parse-as-library \
  -I "$tools_dir/sourcekit" -I "$swift_host" -L "$swift_host" \
  -lSwiftSyntax -lSwiftParser -lSwiftOperators -lSwiftParserDiagnostics \
  -F "$swift_lib" -framework sourcekitdInProc \
  -Xlinker -rpath -Xlinker "$swift_lib" -Xlinker -rpath -Xlinker "$swift_host" \
  "${sources[@]}" "$bundle_accessor" "$tools_dir/fixtures/specification-helper-tests.swift" \
  -o "$fixture_dir/specification-helper-tests"
"$fixture_dir/specification-helper-tests" "$tools_dir/fixtures/specification-helper-warnings.swift" "$fixture_dir"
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
