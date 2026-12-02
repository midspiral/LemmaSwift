#!/usr/bin/env bash
set -euo pipefail

tools_dir="$(cd "$(dirname "$0")" && pwd)"

swift build --package-path "$tools_dir"
bin_dir="$(swift build --package-path "$tools_dir" --show-bin-path)"
LEMMASWIFT="$bin_dir/lemmaswift" "$tools_dir/test-fixtures.sh"
LEMMASWIFT="$bin_dir/lemmaswift" "$tools_dir/test-verification.sh"
"$tools_dir/test-naming.sh"
LEMMASWIFT="$bin_dir/lemmaswift" "$tools_dir/test-annotations.sh"
"$tools_dir/test-workspace.sh"
LEMMASWIFT="$bin_dir/lemmaswift" "$tools_dir/test-workspace-proof.sh"
LEMMASWIFT="$bin_dir/lemmaswift" "$tools_dir/test-compiler-context.sh"
LEMMASWIFT="$bin_dir/lemmaswift" "$tools_dir/test-root-proof.sh"
"$tools_dir/test-nominals.sh"
"$tools_dir/test-structs.sh"
"$tools_dir/test-enums.sh"
"$tools_dir/test-optionals.sh"
"$tools_dir/test-contains.sh"
"$tools_dir/test-all-satisfy.sh"
"$tools_dir/test-text.sh"
LEMMASWIFT="$bin_dir/lemmaswift" "$tools_dir/test-pairs.sh"
LEMMASWIFT="$bin_dir/lemmaswift" "$tools_dir/test-ls-b18.sh"
