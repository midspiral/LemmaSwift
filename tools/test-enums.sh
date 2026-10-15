#!/usr/bin/env bash
set -euo pipefail
tools_dir="$(cd "$(dirname "$0")" && pwd)"
exec "$tools_dir/run-swift-test.sh" enum-tests.swift enums.swift recursive-nominals.swift
