#!/bin/sh

set -eu

repo_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$repo_root"

dafny=${LEMMASWIFT_DAFNY:-dafny}
allowlist=${LEMMASWIFT_DAFNY_AUDIT_ALLOWLIST:-"$repo_root/scripts/dafny-audit-allowlist.txt"}
configurations=$(find example/Proofs examples/Proofs -name dfyconfig.toml -type f -print | LC_ALL=C sort)
if [ -z "$configurations" ]; then
  printf '%s\n' "No generated Dafny configurations found. Generate the proof workspaces first." >&2
  exit 1
fi

temporary=$(mktemp -d "${TMPDIR:-/tmp}/lemmaswift-audit.XXXXXX")
trap 'rm -rf "$temporary"' EXIT HUP INT TERM
: > "$temporary/findings"
: > "$temporary/counts"

printf '%s\n' "$configurations" | while IFS= read -r config_file; do
  if ! "$dafny" audit "$config_file" > "$temporary/output" 2>&1; then
    cat "$temporary/output"
    exit 1
  fi
  cat "$temporary/output"
  sed -n 's/.*Dafny auditor completed with \([0-9][0-9]*\) finding[s]*.*/\1/p' \
    "$temporary/output" >> "$temporary/counts"
  sed -n 's/^\(.*\.dfy\)([0-9][0-9]*,[0-9][0-9]*): Warning: \([^:][^:]*\):.*$/\1:\2/p' \
    "$temporary/output" >> "$temporary/findings"
done

expected_runs=$(printf '%s\n' "$configurations" | wc -l | tr -d '[:space:]')
completed_runs=$(wc -l < "$temporary/counts" | tr -d '[:space:]')
if [ "$completed_runs" -ne "$expected_runs" ]; then
  printf '%s\n' \
    "Expected $expected_runs Dafny audit summaries, but found $completed_runs." >&2
  exit 1
fi

reported=$(awk '{ total += $1 } END { print total + 0 }' "$temporary/counts")
parsed=$(wc -l < "$temporary/findings" | tr -d '[:space:]')
if [ "$reported" -ne "$parsed" ]; then
  printf '%s\n' \
    "Dafny reported $reported audit findings, but LemmaSwift could identify only $parsed." >&2
  exit 1
fi

LC_ALL=C sort "$temporary/findings" > "$temporary/actual"
sed -e '/^[[:space:]]*#/d' -e '/^[[:space:]]*$/d' "$allowlist" \
  | LC_ALL=C sort > "$temporary/expected"
if ! diff -u "$temporary/expected" "$temporary/actual"; then
  printf '%s\n' \
    "Dafny's trusted declarations differ from scripts/dafny-audit-allowlist.txt." >&2
  exit 1
fi

printf '%s\n' "Dafny audit matches the allowlist ($reported trusted declarations)."
