#!/usr/bin/env bash
set -euo pipefail

# Usage:
#   run-swift-test.sh --prebuild-only
#   run-swift-test.sh test.swift [fixture.swift ...] [-- runtime arguments ...]
# Source names are relative to tools/fixtures; compiles the real frontend once
# into a content-hashed LemmaSwiftCore library and links each test harness fast.
tools_dir="$(cd "$(dirname "$0")" && pwd)"
swift_binary="${SWIFT_EXEC:-$(xcrun --find swiftc)}"
swift_lib="$(dirname "$(dirname "$swift_binary")")/lib"
swift_host="$swift_lib/swift/host"
sdk_path="$(xcrun --show-sdk-path)"

sources=()
while IFS= read -r source; do
  [[ "$source" == "$tools_dir/src/CLI/cli.swift" ]] || sources+=("$source")
done < <(find "$tools_dir/src" -name '*.swift' | sort)

cache_key="$(
  {
    printf '%s\n%s\n' "$swift_binary" "$sdk_path"
    "$swift_binary" --version 2>&1 || true
    cat "$tools_dir"/sourcekit/* "${sources[@]}"
  } | shasum -a 256 | awk '{print $1}'
)"
cache_root="${LEMMASWIFT_TEST_CACHE:-${TMPDIR:-/tmp}/lemmaswift-core-cache}"
cache_dir="$cache_root/$cache_key"

if [[ ! -f "$cache_dir/libLemmaSwiftCore.dylib" || ! -f "$cache_dir/LemmaSwiftCore.swiftmodule" ]]; then
  mkdir -p "$cache_root"
  staging="$(mktemp -d "$cache_root/staging.XXXXXX")"
  trap 'rm -rf "$staging"' EXIT
  "$swift_binary" -sdk "$sdk_path" -swift-version 6 -parse-as-library \
    -enable-testing -module-name LemmaSwiftCore \
    -emit-library -emit-module \
    -emit-module-path "$staging/LemmaSwiftCore.swiftmodule" \
    -I "$tools_dir/sourcekit" -I "$swift_host" -L "$swift_host" \
    -lSwiftSyntax -lSwiftParser -lSwiftOperators -lSwiftParserDiagnostics \
    -F "$swift_lib" -framework sourcekitdInProc \
    -Xlinker -rpath -Xlinker "$swift_lib" -Xlinker -rpath -Xlinker "$swift_host" \
    -Xlinker -install_name -Xlinker "@rpath/libLemmaSwiftCore.dylib" \
    "${sources[@]}" -o "$staging/libLemmaSwiftCore.dylib"
  if mv "$staging" "$cache_dir" 2>/dev/null; then
    trap - EXIT
  else
    rm -rf "$staging"
    trap - EXIT
  fi
fi

if (( $# == 1 )) && [[ "$1" == "--prebuild-only" ]]; then
  exit 0
fi

if (( $# == 0 )) || [[ "$1" == "--" ]]; then
  echo "Usage: $0 test.swift [fixture.swift ...] [-- runtime arguments ...]" >&2
  exit 2
fi

test_dir="$(mktemp -d "${TMPDIR:-/tmp}/lemmaswift-swift-test.XXXXXX")"
trap 'rm -rf "$test_dir"' EXIT

harness_src="$tools_dir/fixtures/$1"
shift
harness_wrapped="$test_dir/harness.swift"
{
  printf '@testable import LemmaSwiftCore\n'
  printf '#sourceLocation(file: "%s", line: 1)\n' "$harness_src"
  cat "$harness_src"
} > "$harness_wrapped"

fixtures=("$harness_wrapped")
while (( $# > 0 )) && [[ "$1" != "--" ]]; do
  fixtures+=("$tools_dir/fixtures/$1")
  shift
done
if [[ "${1:-}" == "--" ]]; then shift; fi

"$swift_binary" -sdk "$sdk_path" -swift-version 6 -parse-as-library \
  -I "$cache_dir" -L "$cache_dir" -lLemmaSwiftCore \
  -I "$tools_dir/sourcekit" -I "$swift_host" -L "$swift_host" \
  -lSwiftSyntax -lSwiftParser -lSwiftOperators -lSwiftParserDiagnostics \
  -F "$swift_lib" -framework sourcekitdInProc \
  -Xlinker -rpath -Xlinker "$cache_dir" \
  -Xlinker -rpath -Xlinker "$swift_lib" -Xlinker -rpath -Xlinker "$swift_host" \
  "${fixtures[@]}" -o "$test_dir/tests"
"$test_dir/tests" "$@"
