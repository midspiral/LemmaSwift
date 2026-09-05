#!/bin/sh

# Dafny's audit command does not accept solver options. Verification does, and is deliberately
# bound to the newer Z3 shipped in the checked archive so every machine proves with the same pair.

set -eu

install_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
dafny="$install_root/dafny/dafny"
solver="$install_root/dafny/z3/bin/z3-4.14.1"

case "${1:-}" in
  verify) exec "$dafny" "$@" --solver-path "$solver" ;;
  *) exec "$dafny" "$@" ;;
esac
