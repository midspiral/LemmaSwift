#!/usr/bin/env bash
set -euo pipefail

tools_dir="$(cd "$(dirname "$0")" && pwd)"
test_dir="$(mktemp -d "${TMPDIR:-/tmp}/lemmaswift-nominals.XXXXXX")"
trap 'rm -r "$test_dir"' EXIT
swift_binary="$(xcrun --find swiftc)"
swift_lib="$(dirname "$(dirname "$swift_binary")")/lib"
swift_host="$swift_lib/swift/host"

# Compile the catalog in isolation so these tests establish compiler evidence,
# not a claim that the Dafny backend supports every shape admitted here.
"$swift_binary" -sdk "$(xcrun --show-sdk-path)" -I "$tools_dir/sourcekit" -I "$swift_host" -L "$swift_host" \
  -lSwiftSyntax -lSwiftParser -lSwiftOperators -F "$swift_lib" -framework sourcekitdInProc \
  -Xlinker -rpath -Xlinker "$swift_lib" -Xlinker -rpath -Xlinker "$swift_host" \
  "$tools_dir/src/Compiler/sourcekit.swift" "$tools_dir/src/Frontend/nominals.swift" \
  "$tools_dir/fixtures/nominal-catalog-tests.swift" -o "$test_dir/nominal-tests"
"$test_dir/nominal-tests" "$test_dir/project"
