#!/usr/bin/env bash
set -euo pipefail
tools_dir="$(cd "$(dirname "$0")" && pwd)"
exec "$tools_dir/run-swift-test.sh" contains-tests.swift contains.swift -- "$tools_dir/fixtures/contains.swift"
