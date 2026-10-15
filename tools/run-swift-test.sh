#!/usr/bin/env bash
set -euo pipefail

# Usage: run-swift-test.sh test.swift [fixture.swift ...] [-- runtime arguments ...]
# Source names are relative to tools/fixtures; compile the real frontend, not stubs.
if (( $# == 0 )) || [[ "$1" == "--" ]]; then
  echo "Usage: $0 test.swift [fixture.swift ...] [-- runtime arguments ...]" >&2
  exit 2
fi
tools_dir="$(cd "$(dirname "$0")" && pwd)"
test_dir="$(mktemp -d "${TMPDIR:-/tmp}/lemmaswift-swift-test.XXXXXX")"
trap 'rm -r "$test_dir"' EXIT
fixtures=()
while (( $# > 0 )) && [[ "$1" != "--" ]]; do
  fixtures+=("$tools_dir/fixtures/$1")
  shift
done
if [[ "${1:-}" == "--" ]]; then shift; fi

swift_binary="${SWIFT_EXEC:-$(xcrun --find swiftc)}"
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
  "${sources[@]}" "$bundle_accessor" "${fixtures[@]}" -o "$test_dir/tests"
"$test_dir/tests" "$@"
