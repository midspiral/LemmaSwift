#!/usr/bin/env bash
set -euo pipefail
tools_dir="$(cd "$(dirname "$0")" && pwd)"
scratch="$(mktemp -d /private/tmp/lemmaswift-text-model.XXXXXX)"
trap 'rm -r "$scratch"' EXIT
swift_driver="$(xcrun --find swiftc)"
swift_lib="$(dirname "$(dirname "$swift_driver")")/lib/swift/host"
bin_dir="$(swift build --package-path "$tools_dir" --show-bin-path)"
bundle_accessor="$bin_dir/LemmaSwiftTools.build/DerivedSources/resource_bundle_accessor.swift"
test -f "$bundle_accessor" || { echo "Build tools once before running text model tests." >&2; exit 1; }
"$swift_driver" -sdk "$(xcrun --show-sdk-path)" -swift-version 6 -parse-as-library -I "$swift_lib" -L "$swift_lib" \
  -Xlinker -rpath -Xlinker "$swift_lib" \
  "$tools_dir/src/ir.swift" "$tools_dir/src/text.swift" "$tools_dir/src/unicode.swift" \
  "$bundle_accessor" "$tools_dir/fixtures/text-model-tests.swift" -o "$scratch/text-tests"
"$scratch/text-tests" "$scratch"
for profile in asciiNoCR utf8Bytes unicodeNFC; do
  dafny verify --unicode-char:true --allow-warnings "$scratch/$profile.dfy"
done
