#!/bin/sh

set -eu

repo_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)

for config_file in \
  "$repo_root/example/Proofs/Core/dfyconfig.toml" \
  "$repo_root/examples/Proofs/LemmaSwiftExamples/dfyconfig.toml"
do
  if [ ! -f "$config_file" ]; then
    printf '%s\n' "Missing $config_file. Generate the proof workspace before running Dafny verification." >&2
    exit 1
  fi
  dafny verify "$config_file"
done
