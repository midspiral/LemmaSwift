#!/usr/bin/env bash
set -euo pipefail
tools_dir="$(cd "$(dirname "$0")" && pwd)"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/lemmaswift-naming.XXXXXX")"
trap 'rm -r "$scratch"' EXIT
swift_driver="$(xcrun --find swiftc)"
swift_lib="$(dirname "$(dirname "$swift_driver")")/lib/swift/host"
"$swift_driver" -sdk "$(xcrun --show-sdk-path)" -swift-version 6 -parse-as-library \
  -I "$swift_lib" -L "$swift_lib" -Xlinker -rpath -Xlinker "$swift_lib" \
  -lSwiftSyntax -lSwiftParser \
  "$tools_dir/src/Core/ir.swift" "$tools_dir/src/Core/builtins.swift" "$tools_dir/src/Core/dafny.swift" "$tools_dir/src/Core/dafny-support.swift" \
  "$tools_dir/src/Core/transform.swift" "$tools_dir/src/Core/text.swift" \
  "$tools_dir/fixtures/naming-tests.swift" -o "$scratch/naming-tests"
"$scratch/naming-tests"
