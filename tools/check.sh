#!/usr/bin/env bash
set -euo pipefail

tools_dir="$(cd "$(dirname "$0")" && pwd)"

swift build --package-path "$tools_dir"
bin_dir="$(swift build --package-path "$tools_dir" --show-bin-path)"
export LEMMASWIFT="$bin_dir/lemmaswift"

# Precompile LemmaSwiftCore once so all Swift fixture runners link against it in parallel.
"$tools_dir/run-swift-test.sh" --prebuild-only

ncpu="$(sysctl -n hw.ncpu 2>/dev/null || nproc 2>/dev/null || echo 4)"
default_jobs=$(( ncpu < 8 ? ncpu : 8 ))
jobs="${LEMMASWIFT_JOBS:-$default_jobs}"

# Longest suites first to minimize parallel tail latency.
tests=(
  test-verification.sh
  test-soundness.sh
  test-conformance.sh
  test-optionals.sh
  test-root-proof.sh
  test-all-satisfy.sh
  test-compiler-context.sh
  test-enums.sh
  test-contains.sh
  test-opaque-types.sh
  test-structs.sh
  test-untyped-throws.sh
  test-annotations.sh
  test-pairs.sh
  test-radix-closures.sh
  test-workspace-proof.sh
  test-tutorial.sh
  test-text.sh
  test-ls-b18.sh
  test-naming.sh
  test-nominals.sh
  test-fixtures.sh
  test-workspace.sh
)

log_dir="$(mktemp -d "${TMPDIR:-/tmp}/lemmaswift-check.XXXXXX")"
trap 'rm -rf "$log_dir"' EXIT

export LEMMASWIFT_CHECK_TOOLS_DIR="$tools_dir"
export LEMMASWIFT_CHECK_LOG_DIR="$log_dir"
# Cap inner concurrency inside test-verification.sh so total load stays bounded.
export LEMMASWIFT_INNER_JOBS="${LEMMASWIFT_INNER_JOBS:-4}"

printf '%s\n' "${tests[@]}" | xargs -P "$jobs" -I {} bash -c '
  script="$1"
  log="$LEMMASWIFT_CHECK_LOG_DIR/$script.log"
  start="$(date +%s)"
  if "$LEMMASWIFT_CHECK_TOOLS_DIR/$script" >"$log" 2>&1; then
    end="$(date +%s)"
    printf "PASS %-28s (%ds)\n" "$script" "$((end - start))"
  else
    end="$(date +%s)"
    printf "FAIL %-28s (%ds)\n" "$script" "$((end - start))" >&2
    printf "FAIL" > "$LEMMASWIFT_CHECK_LOG_DIR/$script.fail"
    cat "$log" >&2
  fi
' _ {}

failed=( "$log_dir"/*.fail )
if [[ -e "${failed[0]}" ]]; then
  echo "ERROR: ${#failed[@]} test suite(s) failed." >&2
  exit 1
fi
echo "All ${#tests[@]} LemmaSwift test suites passed (jobs=$jobs)."
