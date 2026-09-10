#!/bin/sh

set -eu

repo_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
if [ "$#" -ne 0 ]; then
  printf '%s\n' "Tool tests use the flat fixture runners; SwiftPM test filtering is not supported." >&2
  exit 1
fi
exec bash "$repo_root/tools/check.sh"
