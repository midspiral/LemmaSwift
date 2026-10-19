#!/usr/bin/env bash
set -euo pipefail
tools_dir="$(cd "$(dirname "$0")" && pwd)"
exec "$tools_dir/run-swift-test.sh" all-satisfy-tests.swift all-satisfy.swift -- "$tools_dir/fixtures/all-satisfy.swift"
