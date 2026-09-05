#!/bin/sh

set -eu

repo_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
project_dir="$repo_root/example"

cd "$project_dir"
./Scripts/generate-project.sh

cache_root="$repo_root/.cache/clang"
mkdir -p "$cache_root"

export CLANG_MODULE_CACHE_PATH="$cache_root"
derived_data="$repo_root/.derivedData/Wordle"
mkdir -p "$derived_data"

exec xcodebuild \
  -project Wordle.xcodeproj \
  -scheme Wordle \
  -configuration Debug \
  -destination 'generic/platform=iOS' \
  -derivedDataPath "$derived_data" \
  CODE_SIGNING_ALLOWED=NO \
  build
