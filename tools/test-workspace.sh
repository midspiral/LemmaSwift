#!/usr/bin/env bash
set -euo pipefail

tools_dir="$(cd "$(dirname "$0")" && pwd)"
test_dir="$(mktemp -d "${TMPDIR:-/tmp}/lemmaswift-workspace.XXXXXX")"
trap 'rm -r "$test_dir"' EXIT

# This runner tests configuration and filesystem contracts independently of Swift
# semantic translation. Full configured-module proofs run in the repository gate.
swiftc "$tools_dir"/src/CLI/config.swift "$tools_dir"/src/Trust/proof_additions.swift "$tools_dir"/src/Trust/workspace.swift \
  "$tools_dir"/fixtures/workspace-contract-tests.swift -o "$test_dir/workspace-tests"
"$test_dir/workspace-tests" "$test_dir/project"
