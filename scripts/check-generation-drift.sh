#!/bin/sh

set -eu

repo_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
project_dir="$repo_root/example"

cd "$project_dir"
./Scripts/generate-project.sh

cd "$repo_root"
exec git diff --exit-code -- example/Wordle.xcodeproj
