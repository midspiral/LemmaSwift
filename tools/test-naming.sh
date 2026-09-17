#!/usr/bin/env bash
set -euo pipefail
tools_dir="$(cd "$(dirname "$0")" && pwd)"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/lemmaswift-naming.XXXXXX")"
trap 'rm -r "$scratch"' EXIT
swift_driver="$(xcrun --find swiftc)"
swift_lib="$(dirname "$(dirname "$swift_driver")")/lib/swift/host"
bin_dir="$(swift build --package-path "$tools_dir" --show-bin-path)"
bundle_accessor="$bin_dir/LemmaSwiftTools.build/DerivedSources/resource_bundle_accessor.swift"
"$swift_driver" -sdk "$(xcrun --show-sdk-path)" -swift-version 6 -parse-as-library \
  -I "$swift_lib" -L "$swift_lib" -Xlinker -rpath -Xlinker "$swift_lib" \
  "$tools_dir/src/ir.swift" "$tools_dir/src/dafny.swift" "$tools_dir/src/transform.swift" \
  "$tools_dir/src/text.swift" "$tools_dir/src/unicode.swift" \
  "$bundle_accessor" "$tools_dir/fixtures/naming-tests.swift" -o "$scratch/naming-tests"
"$scratch/naming-tests"
