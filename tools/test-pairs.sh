#!/usr/bin/env bash
set -euo pipefail

tools_dir="$(cd "$(dirname "$0")" && pwd)"
fixture_dir="$(mktemp -d "${TMPDIR:-/tmp}/lemmaswift-pairs.XXXXXX")"
trap 'rm -r "$fixture_dir"' EXIT

command -v dafny >/dev/null || { echo "ERROR: paired proofs require Dafny" >&2; exit 1; }
if [[ -n "${LEMMASWIFT:-}" ]]; then
  swift_path="$(command -v "$LEMMASWIFT")"
  [[ "$swift_path" == /* ]] || swift_path="$(pwd)/$swift_path"
  swift_cli=("$swift_path")
else
  swift_cli=(swift run --package-path "$tools_dir" --quiet lemmaswift)
fi

# Pin the published upstream reference, without changing any global installation.
# LSC is an explicit caller-provided executable override, reported as such.
if [[ -n "${LSC:-}" ]]; then
  lsc_path="$(command -v "$LSC")"
  [[ "$lsc_path" == /* ]] || lsc_path="$(pwd)/$lsc_path"
  echo "LemmaScript reference override: $lsc_path"
else
  reference_version="0.6.1"
  command -v npm >/dev/null || { echo "ERROR: paired proofs require npm or LSC" >&2; exit 1; }
  npm install --prefix "$fixture_dir/reference" --no-save --package-lock=false \
    --ignore-scripts --no-audit --no-fund "lemmascript@$reference_version"
  package_path="$fixture_dir/reference/node_modules/lemmascript/package.json"
  installed_version="$(node -e 'console.log(require(process.argv[1]).version)' "$package_path")"
  [[ "$installed_version" == "$reference_version" ]] || { echo "ERROR: reference version mismatch" >&2; exit 1; }
  lsc_path="$fixture_dir/reference/node_modules/.bin/lsc"
  echo "LemmaScript reference: $installed_version"
fi

mkdir "$fixture_dir/positive" "$fixture_dir/negative"
cp "$tools_dir/fixtures/paired.ts" "$tools_dir/fixtures/paired.swift" \
  "$tools_dir/fixtures/LemmaScript-files.txt" "$fixture_dir/positive/"

# Both tools must prove the same contracts and index-safety obligations. Each
# retains its own language-specific model; generated Dafny need not be identical.
(
  cd "$fixture_dir/positive"
  "$lsc_path" check
  "${swift_cli[@]}" check paired.swift
)

# Mutate the implementation, retaining the contract. Both proof runs must fail.
# The negative project has its own manifest; the committed positive gate stays green.
sed 's/return value + 1;/return value;/' "$tools_dir/fixtures/paired.ts" >"$fixture_dir/negative/paired.ts"
sed 's/return value + 1$/return value/' "$tools_dir/fixtures/paired.swift" >"$fixture_dir/negative/paired.swift"
cp "$tools_dir/fixtures/LemmaScript-files.txt" "$fixture_dir/negative/"
cmp -s "$fixture_dir/positive/paired.ts" "$fixture_dir/negative/paired.ts" && exit 1
cmp -s "$fixture_dir/positive/paired.swift" "$fixture_dir/negative/paired.swift" && exit 1
(
  cd "$fixture_dir/negative"
  if "$lsc_path" check >lemmascript.log 2>&1; then
    echo "ERROR: LemmaScript accepted the false increment postcondition" >&2
    exit 1
  fi
  if "${swift_cli[@]}" check paired.swift >lemmaswift.log 2>&1; then
    echo "ERROR: LemmaSwift accepted the false increment postcondition" >&2
    exit 1
  fi
  for log in lemmascript.log lemmaswift.log; do
    grep -qi 'postcondition' "$log" || { cat "$log" >&2; exit 1; }
  done
)
echo "Paired proofs passed: magnitude, generic head/length, bounded increment, and false-contract rejection."
