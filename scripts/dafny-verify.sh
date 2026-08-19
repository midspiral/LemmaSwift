#!/bin/sh

set -eu

repo_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
proofs_dir="$repo_root/example/Proofs"
config_file="$proofs_dir/dfyconfig.toml"

if [ ! -f "$config_file" ]; then
  printf '%s\n' "Missing $config_file. Add the mirrored proof workspace before running Dafny verification." >&2
  exit 1
fi

exec dafny verify "$config_file"
