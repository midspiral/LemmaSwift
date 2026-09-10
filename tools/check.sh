#!/usr/bin/env bash
set -euo pipefail

tools_dir="$(cd "$(dirname "$0")" && pwd)"

for source in "$tools_dir"/src/*.swift; do
  [[ "$(wc -l <"$source")" -le 200 ]] || {
    echo "ERROR: $source exceeds the 200-line source limit" >&2
    exit 1
  }
done

swift build --package-path "$tools_dir"
bin_dir="$(swift build --package-path "$tools_dir" --show-bin-path)"
LEMMASWIFT="$bin_dir/lemmaswift" "$tools_dir/test-fixtures.sh"
LEMMASWIFT="$bin_dir/lemmaswift" "$tools_dir/test-verification.sh"
LEMMASWIFT="$bin_dir/lemmaswift" "$tools_dir/test-pairs.sh"
