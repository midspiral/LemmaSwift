#!/usr/bin/env bash
# Capture the CLI's observable output as golden files, so a refactor can be proved
# behaviour-preserving beyond what the 25 unit tests cover.
#
#   capture-goldens.sh <package-dir> <output-dir>
#
# Runs every CLI command over the example app's annotated sources from the repo root,
# recording stdout, stderr and exit status. Diff two output dirs to compare builds.
set -uo pipefail

PACKAGE_DIR="${1:?usage: capture-goldens.sh <package-dir> <output-dir>}"
OUT_DIR="${2:?usage: capture-goldens.sh <package-dir> <output-dir>}"
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BIN="$PACKAGE_DIR/.build/debug/lemmaswift"

[ -x "$BIN" ] || { echo "no lemmaswift binary at $BIN — run swift build in $PACKAGE_DIR first" >&2; exit 1; }
mkdir -p "$OUT_DIR"

run_case() {
  local name="$1"; shift
  # Run from the repo root so lemmaswift.toml resolves and paths stay relative.
  ( cd "$REPO_ROOT" && "$BIN" "$@" ) >"$OUT_DIR/$name.stdout" 2>"$OUT_DIR/$name.stderr"
  echo "$?" >"$OUT_DIR/$name.exit"
  # Strip the absolute package path so baseline and refactored builds compare equal.
  # Normalise things that legitimately vary run to run: the package path, the repo
  # path, and heap addresses that NSError bakes into its description.
  sed -i '' "s|$PACKAGE_DIR|<PACKAGE>|g; s|$REPO_ROOT|<REPO>|g; s|0x[0-9a-f]\{6,\}|<ADDR>|g" \
    "$OUT_DIR/$name.stdout" "$OUT_DIR/$name.stderr" 2>/dev/null
  printf '  %-24s exit=%s  stdout=%sB\n' "$name" "$(cat "$OUT_DIR/$name.exit")" \
    "$(wc -c <"$OUT_DIR/$name.stdout" | tr -d ' ')"
}

echo "capturing goldens from $BIN"
run_case version              version
run_case help                 help
run_case extract-configured   extract
run_case extract-compact      extract --compact
run_case info-configured      info
run_case info-compact         info --compact
run_case proof-paths          proof-paths
run_case extract-one-file     extract example/Sources/Core/Features/WordGame/Core/Models/GuessScorer.swift
run_case info-one-file        info   example/Sources/Core/Features/WordGame/Core/Models/GuessScorer.swift
run_case extract-kernel       extract example/Sources/Core/Features/WordGame/Core/Models/WordGameScoringKernel.swift
run_case err-unknown-command  bogus
run_case err-no-paths         extract --config /nonexistent/lemmaswift.toml
run_case err-non-swift        extract README.md
echo "wrote $(find "$OUT_DIR" -type f | wc -l | tr -d ' ') files to $OUT_DIR"
