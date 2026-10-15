#!/usr/bin/env bash
set -euo pipefail
tools_dir="$(cd "$(dirname "$0")" && pwd)"
test_dir="$(mktemp -d "${TMPDIR:-/tmp}/lemmaswift-contains-tests.XXXXXX")"
trap 'rm -r "$test_dir"' EXIT
swift_binary="${SWIFT_EXEC:-$(xcrun --find swiftc)}"
swift_lib="$(dirname "$(dirname "$swift_binary")")/lib"
swift_host="$swift_lib/swift/host"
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
  "${sources[@]}" "$bundle_accessor" "$tools_dir/fixtures/contains.swift" \
  "$tools_dir/fixtures/contains-tests.swift" -o "$test_dir/contains-tests"
"$test_dir/contains-tests" "$tools_dir/fixtures/contains.swift"
