#!/usr/bin/env bash
set -euo pipefail

tools_dir="$(cd "$(dirname "$0")" && pwd)"
repo_root="$(cd "$tools_dir/.." && pwd)"
dafny="${LEMMASWIFT_DAFNY:-dafny}"
command -v "$dafny" >/dev/null || { echo "ERROR: root proofs require Dafny" >&2; exit 1; }
command -v jq >/dev/null || { echo "ERROR: root proofs require jq" >&2; exit 1; }
if [[ -n "${LEMMASWIFT:-}" ]]; then
  cli=("$LEMMASWIFT")
else
  cli=(swift run --package-path "$tools_dir" --quiet lemmaswift)
fi
test_dir="$(mktemp -d "${TMPDIR:-/tmp}/lemmaswift-root-proof.XXXXXX")"
test_dir="$(cd "$test_dir" && pwd)"
[[ "$test_dir" == */lemmaswift-root-proof.* && -d "$test_dir" ]] || {
  echo "ERROR: invalid root-proof temporary directory" >&2
  exit 1
}
readonly test_dir
trap 'rm -r -- "$test_dir"' EXIT

fail() {
  echo "ERROR: $1" >&2
  exit 1
}

checked() {
  local checkout="$1" label="$2"
  if ! "${cli[@]}" check --config "$checkout/lemmaswift.toml" \
    >"$test_dir/$label-stdout" 2>"$test_dir/$label-stderr"; then
    sed -n '1,100p' "$test_dir/$label-stderr" >&2
    fail "$label did not verify the authentic root module"
  fi
  rg -Fq "0 errors" "$test_dir/$label-stdout" || {
    sed -n '1,100p' "$test_dir/$label-stdout" >&2
    fail "$label did not report successful proof"
  }
}

fresh() {
  local checkout="$1" label="$2"
  if ! "${cli[@]}" freshness --config "$checkout/lemmaswift.toml" \
    >"$test_dir/$label-stdout" 2>"$test_dir/$label-stderr"; then
    sed -n '1,100p' "$test_dir/$label-stderr" >&2
    fail "$label was not fresh before regeneration"
  fi
  rg -Fq "Proof workspace is fresh" "$test_dir/$label-stdout" || {
    sed -n '1,100p' "$test_dir/$label-stdout" >&2
    fail "$label lost the freshness diagnostic"
  }
}

checkout_a="$test_dir/checkout-a"
checkout_b="$test_dir/checkout-b"
mkdir -p "$checkout_a/example/Sources" "$test_dir/unrelated"
cp "$repo_root/lemmaswift.toml" "$checkout_a/"
cp -R "$repo_root/example/Sources/Core" "$checkout_a/example/Sources/"
cp -R "$repo_root/example/Proofs" "$checkout_a/example/"

# Check all original Core files, not a filtered or rewritten attempt-count fixture.
# A records this machine's external SDK/toolchain metadata. That metadata is not
# required to be fresh across installations, but none of the proof inputs may drift.
cd "$test_dir/unrelated"
checked "$checkout_a" "check-a"
diff -r "$repo_root/example/Proofs/Core" "$checkout_a/example/Proofs/Core" \
  || fail "root check changed the repository proof baseline"

relative_proof="Features/WordGame/Core/Models/WordGameAttemptRules.dfy"
proof="$checkout_a/example/Proofs/Core/$relative_proof"
source="$checkout_a/example/Sources/Core/${relative_proof%.dfy}.swift"
project="$checkout_a/example/Proofs/Core/dfyconfig.toml"
manifest="$checkout_a/example/Proofs/proof-manifest.json"
for contract in \
  '//@ requires completed >= 0' \
  '//@ requires maximum > 0' \
  '//@ ensures \result >= 1' \
  '//@ ensures \result <= maximum'; do
  rg -Fq "$contract" "$source" || fail "root source lost contract: $contract"
done
for declaration in \
  'function WordRules_attemptNumber(completed: int, maximum: int): int' \
  '  requires (completed >= 0)' \
  '  requires (maximum > 0)' \
  '  ensures (WordRules_attemptNumber(completed, maximum) >= 1)' \
  '  ensures (WordRules_attemptNumber(completed, maximum) <= maximum)'; do
  rg -Fxq "$declaration" "$proof" || fail "root proof lost declaration: $declaration"
done
rg -Fxq "includes = [\"$relative_proof\",\"__LemmaSwiftSupport.dfy\"]" "$project" \
  || fail "root project does not list exactly the owned proof and shared support"

(cd "$checkout_a/example/Sources/Core" && rg --files -g '*.swift' | LC_ALL=C sort) \
  >"$test_dir/root-sources"
source_count="$(wc -l < "$test_dir/root-sources" | tr -d '[:space:]')"
[[ "$source_count" -gt 1 ]] || fail "root test did not retain the complete compilation module"
jq -e --arg proof "$relative_proof" --argjson count "$source_count" \
  --rawfile sources "$test_dir/root-sources" '
  (.modules | length) == 1 and
  (.modules[0] |
    .configuration.name == "Core" and
    .configuration.sourceRoot == "example/Sources/Core" and
    .configuration.proofRoot == "example/Proofs/Core" and
    .configuration.integerModel == "mathematical" and
    .configuration.sources == null and
    .configuration.compilationSources == null and
    (.sourceHashes | length) == $count and
    (.sourceHashes | keys) == ($sources | split("\n") | map(select(length > 0)) | sort) and
    (.generatedHashes | keys) == [$proof, "__LemmaSwiftSupport.dfy"] and
    (.proofHashes | keys) == [$proof, "__LemmaSwiftSupport.dfy"])
' "$manifest" >/dev/null || {
  jq '.modules' "$manifest" >&2
  fail "root manifest does not own the exact proofs and complete compilation inputs"
}
fresh "$checkout_a" "fresh-a"

# B is an unchanged second checkout on this same installation. Freshness must
# succeed from an unrelated working directory before B receives its first check.
mkdir "$checkout_b"
cp "$checkout_a/lemmaswift.toml" "$checkout_b/"
cp -R "$checkout_a/example" "$checkout_b/"
fresh "$checkout_b" "fresh-b"
diff -r "$checkout_a/example/Proofs" "$checkout_b/example/Proofs" \
  || fail "relocated freshness changed the proof workspace"
checked "$checkout_b" "check-b"
if ! "$dafny" audit "$checkout_b/example/Proofs/Core/dfyconfig.toml" \
  >"$test_dir/audit" 2>&1; then
  sed -n '1,100p' "$test_dir/audit" >&2
  fail "Dafny rejected the relocated root audit"
fi
audit_summary="$(sed -n '/^Dafny auditor completed with /p' "$test_dir/audit")"
[[ "$audit_summary" == "Dafny auditor completed with 0 findings" ]] || {
  sed -n '1,100p' "$test_dir/audit" >&2
  fail "root audit did not report exactly zero trusted declarations"
}
diff -r "$checkout_a/example/Proofs" "$checkout_b/example/Proofs" \
  || fail "relocated check changed proof inputs or the recorded manifest"

echo "Root proofs passed: complete $source_count-source Core module, committed proof baseline, unchanged contracts, fresh checkout relocation, and zero audit findings."
