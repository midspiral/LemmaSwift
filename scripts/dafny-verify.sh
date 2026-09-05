#!/bin/sh

set -eu

repo_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$repo_root"
dafny=${LEMMASWIFT_DAFNY:-dafny}

configurations=$(find example/Proofs examples/Proofs -name dfyconfig.toml -type f -print | LC_ALL=C sort)
if [ -z "$configurations" ]; then
  printf '%s\n' "No generated Dafny configurations found. Generate the proof workspaces first." >&2
  exit 1
fi

printf '%s\n' "$configurations" | while IFS= read -r config_file; do
  "$dafny" verify "$config_file"
done
