#!/usr/bin/env bash
set -euo pipefail
tools_dir="$(cd "$(dirname "$0")" && pwd)"
exec "$tools_dir/run-swift-test.sh" map-tests.swift map.swift -- "$tools_dir/fixtures/map.swift"
