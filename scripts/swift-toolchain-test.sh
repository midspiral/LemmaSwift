#!/bin/sh

set -eu

repo_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$repo_root/toolchain"

cache_root="$repo_root/.cache/clang"
mkdir -p "$cache_root"

# SourceKitten talks to the process-global sourcekitd service. Keep compiler-backed fixtures
# serial so independent Swift Testing tasks cannot race that service.
CLANG_MODULE_CACHE_PATH="$cache_root" exec swift test --disable-sandbox --no-parallel "$@"
