#!/usr/bin/env bash
set -euo pipefail
tools_dir="$(cd "$(dirname "$0")" && pwd)"
scratch="$(mktemp -d /private/tmp/lemmaswift-text-model.XXXXXX)"
trap 'rm -r "$scratch"' EXIT
swift_driver="$(xcrun --find swiftc)"
swift_lib="$(dirname "$(dirname "$swift_driver")")/lib/swift/host"
"$swift_driver" -sdk "$(xcrun --show-sdk-path)" -swift-version 6 -parse-as-library -I "$swift_lib" -L "$swift_lib" \
  -lSwiftSyntax -lSwiftParser \
  -Xlinker -rpath -Xlinker "$swift_lib" \
  "$tools_dir/src/ir.swift" "$tools_dir/src/text.swift" \
  "$tools_dir/fixtures/text-model-tests.swift" -o "$scratch/text-tests"
"$scratch/text-tests" "$scratch"
dafny verify --unicode-char:true --allow-warnings "$scratch/asciiNoCR.dfy"
