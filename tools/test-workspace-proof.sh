#!/usr/bin/env bash
set -euo pipefail

tools_dir="$(cd "$(dirname "$0")" && pwd)"
dafny="${LEMMASWIFT_DAFNY:-dafny}"
command -v "$dafny" >/dev/null || { echo "ERROR: workspace proofs require Dafny" >&2; exit 1; }
command -v jq >/dev/null || { echo "ERROR: workspace proofs require jq" >&2; exit 1; }
if [[ -n "${LEMMASWIFT:-}" ]]; then
  cli=("$LEMMASWIFT")
else
  cli=(swift run --package-path "$tools_dir" --quiet lemmaswift)
fi
test_dir="$(mktemp -d "${TMPDIR:-/tmp}/lemmaswift-workspace-proof.XXXXXX")"
trap 'rm -r "$test_dir"' EXIT

fail() {
  echo "ERROR: $1" >&2
  exit 1
}

checked() {
  if ! "${cli[@]}" check --config "$test_dir/lemmaswift.toml" \
    >"$test_dir/stdout" 2>"$test_dir/stderr"; then
    sed -n '1,100p' "$test_dir/stderr" >&2
    fail "configured nested module did not verify"
  fi
  grep -Fq "0 errors" "$test_dir/stdout" || fail "configured check did not report successful proof"
}

# These are real compiler and Dafny inputs, not the renderer stub used by the
# filesystem contract tests. The generated includes must be accepted as TOML.
mkdir -p "$test_dir/Sources/Selected folder/Nested \"proof\"" "$test_dir/Proofs/Core"
cat >"$test_dir/lemmaswift.toml" <<'TOML'
version = 1
[[modules]]
name = "Core"
sourceRoot = "Sources"
proofRoot = "Proofs/Core"
sources = ["Selected folder"]
TOML
cat >"$test_dir/Sources/Selected folder/Nested \"proof\"/Core.swift" <<'SWIFT'
//@ verify
//@ pure
//@ ensures \result == value
func identity(_ value: Int) -> Int {
  return value
}
SWIFT
# Neither an unrelated proof nor an excluded source belongs to this module.
cat >"$test_dir/Proofs/Core/Unrelated.dfy" <<'DAFNY'
lemma UnrelatedFalseProof()
  ensures false
{}
DAFNY
cat >"$test_dir/Sources/Excluded.swift" <<'SWIFT'
//@ verify
//@ pure
//@ ensures false
func excluded() -> Int { 0 }
SWIFT

checked
project="$test_dir/Proofs/Core/dfyconfig.toml"
proof="$test_dir/Proofs/Core/Selected folder/Nested \"proof\"/Core.dfy"
[[ -f "$proof" && -f "$proof.gen" ]] || fail "proof artifacts did not mirror the nested source path"
grep -Fxq 'includes = ["Selected folder/Nested \"proof\"/Core.dfy","__LemmaSwiftSupport.dfy"]' "$project" \
  || fail "project does not list the exact module proof inputs with valid escaping"
if ! "$dafny" verify --verification-time-limit 30 "$project" >"$test_dir/direct-proof" 2>&1; then
  sed -n '1,100p' "$test_dir/direct-proof" >&2
  fail "Dafny rejected the published nested project"
fi
grep -Fq "0 errors" "$test_dir/direct-proof" || fail "published project did not report successful proof"
"${cli[@]}" freshness --config "$test_dir/lemmaswift.toml" >"$test_dir/freshness"

# Authored proof additions survive regeneration and are verified, not discarded.
cat >>"$proof" <<'DAFNY'

lemma AuthoredWorkspaceAddition()
  ensures true
{}
DAFNY
if "${cli[@]}" freshness --config "$test_dir/lemmaswift.toml" >"$test_dir/stdout" 2>"$test_dir/stderr"; then
  fail "authored proof edit did not make the workspace stale"
fi
grep -Fq "Proof workspace is stale" "$test_dir/stderr" || fail "proof edit failed for an unexpected reason"
# Changing the generated declarations exercises the merge, not just a manifest
# refresh of an unchanged baseline.
cat >>"$test_dir/Sources/Selected folder/Nested \"proof\"/Core.swift" <<'SWIFT'

//@ verify
//@ pure
//@ ensures \result == !value
func invert(_ value: Bool) -> Bool {
  return !value
}
SWIFT
"${cli[@]}" regen --config "$test_dir/lemmaswift.toml" >"$test_dir/regen"
grep -Fq "lemma AuthoredWorkspaceAddition()" "$proof" || fail "regeneration lost the authored proof addition"
checked
grep -Fq "lemma AuthoredWorkspaceAddition()" "$proof" || fail "check lost the authored proof addition"
"${cli[@]}" freshness --config "$test_dir/lemmaswift.toml" >"$test_dir/freshness"

# A second checkout on the same toolchain must be fresh before regeneration.
# Copy the complete module and its authored proofs, not just the selected file.
relocated="$test_dir/relocated"
mkdir "$relocated"
cp "$test_dir/lemmaswift.toml" "$relocated/"
cp -R "$test_dir/Sources" "$test_dir/Proofs" "$relocated/"
"${cli[@]}" freshness --config "$relocated/lemmaswift.toml" >"$test_dir/relocated-freshness"
"${cli[@]}" check --config "$relocated/lemmaswift.toml" >"$test_dir/relocated-check"
grep -Fq "0 errors" "$test_dir/relocated-check" || fail "relocated complete module did not verify"
if ! "$dafny" audit "$relocated/Proofs/Core/dfyconfig.toml" >"$test_dir/relocated-audit" 2>&1; then
  sed -n '1,100p' "$test_dir/relocated-audit" >&2
  fail "Dafny rejected the relocated audit"
fi
audit_summary="$(sed -n '/^Dafny auditor completed with /p' "$test_dir/relocated-audit")"
[[ "$audit_summary" == "Dafny auditor completed with 0 findings" ]] || {
  sed -n '1,100p' "$test_dir/relocated-audit" >&2
  fail "relocated audit did not report zero findings"
}
diff -r "$test_dir/Proofs" "$relocated/Proofs" || fail "relocated check changed committed proof inputs"

# Default whole-module scan (sources unset): unverified sibling files still belong to the
# compilation module and manifest sourceHashes, while only verified files emit proofs.
whole_a="$test_dir/whole-a"
whole_b="$test_dir/whole-b"
mkdir -p "$whole_a/Sources/Core/Rules" "$whole_a/Sources/Core/Support" "$test_dir/unrelated"
cat >"$whole_a/lemmaswift.toml" <<'TOML'
version = 1

[[modules]]
name = "Core"
sourceRoot = "Sources/Core"
proofRoot = "Proofs/Core"
TOML
cat >"$whole_a/Sources/Core/Support/Types.swift" <<'SWIFT'
public enum Rules {}
public struct UnverifiedHelper {
  public let label: String
}
SWIFT
cat >"$whole_a/Sources/Core/Rules/AttemptRules.swift" <<'SWIFT'
extension Rules {
  //@ pure
  //@ verify
  //@ requires completed >= 0
  //@ requires maximum > 0
  //@ ensures \result >= 1
  //@ ensures \result <= maximum
  public static func attemptNumber(completed: Int, maximum: Int) -> Int {
    if completed >= maximum {
      return maximum
    } else {
      return completed + 1
    }
  }
}
SWIFT
(
  cd "$test_dir/unrelated"
  "${cli[@]}" check --config "$whole_a/lemmaswift.toml" >"$test_dir/whole-check" 2>"$test_dir/whole-check.err" \
    || { sed -n '1,100p' "$test_dir/whole-check.err" >&2; fail "whole-module check failed"; }
  grep -Fq "0 errors" "$test_dir/whole-check" || fail "whole-module check did not report 0 errors"
  "${cli[@]}" freshness --config "$whole_a/lemmaswift.toml" >"$test_dir/whole-fresh-a" \
    || fail "whole-module freshness failed"
)
jq -e '
  (.modules | length) == 1 and
  (.modules[0] |
    .configuration.name == "Core" and
    .configuration.sources == null and
    .configuration.compilationSources == null and
    (.sourceHashes | keys | sort) == ["Rules/AttemptRules.swift", "Support/Types.swift"] and
    (.generatedHashes | keys | sort) == ["Rules/AttemptRules.dfy", "__LemmaSwiftSupport.dfy"] and
    (.proofHashes | keys | sort) == ["Rules/AttemptRules.dfy", "__LemmaSwiftSupport.dfy"] and
    .verified == true)
' "$whole_a/Proofs/proof-manifest.json" >/dev/null || {
  jq '.modules' "$whole_a/Proofs/proof-manifest.json" >&2
  fail "whole-module manifest did not track all compilation inputs and exact proof artifacts"
}
mkdir "$whole_b"
cp "$whole_a/lemmaswift.toml" "$whole_b/"
cp -R "$whole_a/Sources" "$whole_a/Proofs" "$whole_b/"
(
  cd "$test_dir/unrelated"
  "${cli[@]}" freshness --config "$whole_b/lemmaswift.toml" >"$test_dir/whole-fresh-b" \
    || fail "relocated whole-module workspace was not fresh"
  "${cli[@]}" check --config "$whole_b/lemmaswift.toml" >"$test_dir/whole-check-b" \
    || fail "relocated whole-module check failed"
)
"$dafny" audit "$whole_b/Proofs/Core/dfyconfig.toml" | grep -Fq "Dafny auditor completed with 0 findings" \
  || fail "relocated whole-module audit did not report zero findings"
diff -r "$whole_a/Proofs" "$whole_b/Proofs" || fail "relocated whole-module check modified proofs"

# Do not broaden the existing path policy to make encoding tests pass.
sed 's/Selected folder"/Selected folder\\\\forbidden.swift"/' "$test_dir/lemmaswift.toml" >"$test_dir/backslash.toml"
if "${cli[@]}" check --config "$test_dir/backslash.toml" >"$test_dir/stdout" 2>"$test_dir/stderr"; then
  fail "configured backslash path unexpectedly succeeded"
fi
grep -Fq "sources must be an array of nonempty strings with paths inside sourceRoot" "$test_dir/stderr" \
  || fail "backslash path failed for an unexpected reason"

# Failed verification on modified Swift must not silently point at stale on-disk
# line numbers: mark the staged file, inline the failing Dafny line, and point
# to --emit-only / regen while keeping on-disk proofs untouched.
cp "$proof" "$test_dir/proof-before-fail.dfy"
cat >>"$test_dir/Sources/Selected folder/Nested \"proof\"/Core.swift" <<'SWIFT'

//@ verify
//@ ensures \result == 999
func brokenContract(_ value: Int) -> Int {
  return value
}
SWIFT
if "${cli[@]}" check --config "$test_dir/lemmaswift.toml" >"$test_dir/stdout" 2>"$test_dir/stderr"; then
  fail "broken contract unexpectedly verified"
fi
grep -Fq "staged, not written to disk" "$test_dir/stderr" \
  || { sed -n '1,60p' "$test_dir/stderr" >&2; fail "failed diagnostic did not flag staged unwritten proof file"; }
grep -Fq "Swift: brokenContract" "$test_dir/stderr" \
  || { sed -n '1,60p' "$test_dir/stderr" >&2; fail "failed diagnostic did not attribute Swift owner"; }
grep -Fq "    > " "$test_dir/stderr" \
  || { sed -n '1,60p' "$test_dir/stderr" >&2; fail "failed diagnostic did not inline the failing staged Dafny line"; }
grep -Fq "lemmaswift check --emit-only" "$test_dir/stderr" \
  || { sed -n '1,60p' "$test_dir/stderr" >&2; fail "failed diagnostic did not mention --emit-only / regen"; }
cmp -s "$proof" "$test_dir/proof-before-fail.dfy" \
  || fail "failed check overwrote on-disk proof file"

echo "Workspace proofs passed: nested TOML paths, explicit inputs, authored additions, checkout relocation, freshness, failed-proof diagnostics, and path-policy rejection."
