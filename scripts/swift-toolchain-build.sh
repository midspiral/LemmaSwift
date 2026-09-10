#!/bin/sh

set -eu

repo_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$repo_root/tools"

cache_root="$repo_root/.cache/clang"
mkdir -p "$cache_root"

CLANG_MODULE_CACHE_PATH="$cache_root" exec swift build --disable-sandbox
