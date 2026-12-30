#!/usr/bin/env bash
set -euo pipefail

# End-to-end verification of the published user tutorials directly from their
# Markdown source files so tutorial code, configs, generated Dafny excerpts,
# authored proofs, and native Swift harnesses cannot silently drift.

tools_dir="$(cd "$(dirname "$0")" && pwd)"
repo_root="$(cd "$tools_dir/.." && pwd)"
tutorials_dir="$repo_root/site/src/content/docs/tutorials"

dafny_bin="${LEMMASWIFT_DAFNY:-$(command -v dafny || true)}"
[[ -n "$dafny_bin" && -x "$dafny_bin" ]] || { echo "ERROR: tutorial tests require Dafny" >&2; exit 1; }
swift_bin="${SWIFT_EXEC:-$(xcrun --find swiftc 2>/dev/null || command -v swiftc || true)}"
[[ -n "$swift_bin" && -x "$swift_bin" ]] || { echo "ERROR: tutorial tests require swiftc" >&2; exit 1; }

if [[ -n "${LEMMASWIFT:-}" ]]; then
  cli=("$LEMMASWIFT")
else
  cli=(swift run --package-path "$tools_dir" --quiet lemmaswift)
fi

test_dir="$(mktemp -d "${TMPDIR:-/tmp}/lemmaswift-tutorial.XXXXXX")"
trap 'rm -rf "$test_dir"' EXIT

fail() {
  echo "ERROR: $1" >&2
  exit 1
}

extract_block() {
  local md_file="$1"
  local lang="$2"
  local index="$3"
  local out_file="$4"
  python3 - "$md_file" "$lang" "$index" "$out_file" <<'PY'
import re, sys

md_path, want_lang, want_idx_s, out_path = sys.argv[1:5]
want_idx = int(want_idx_s)
text = open(md_path, encoding="utf-8").read()
blocks = [m.group(2) for m in re.finditer(r"^```([A-Za-z0-9_-]*)\n(.*?)^```$", text, re.M | re.S) if m.group(1) == want_lang]
if want_idx >= len(blocks):
    sys.stderr.write(f"ERROR: {md_path} has only {len(blocks)} '{want_lang}' fenced block(s); requested index {want_idx}\n")
    sys.exit(1)
with open(out_path, "w", encoding="utf-8") as f:
    f.write(blocks[want_idx])
PY
}

# ---------------------------------------------------------------------------
# Tutorial 1: Hello, LemmaSwift
# ---------------------------------------------------------------------------
hello_md="$tutorials_dir/hello-lemmaswift.md"
hello_dir="$test_dir/hello"
mkdir -p "$hello_dir/Sources/Core"

extract_block "$hello_md" swift 0 "$hello_dir/Sources/Core/Clamp.swift"
extract_block "$hello_md" toml  0 "$hello_dir/lemmaswift.toml"
extract_block "$hello_md" swift 1 "$hello_dir/false-ensures.swift"

# Direct-file gen + check outside the configured workspace first.
mkdir -p "$test_dir/standalone"
cp "$hello_dir/Sources/Core/Clamp.swift" "$test_dir/standalone/Clamp.swift"
(cd "$test_dir/standalone" && "${cli[@]}" gen Clamp.swift >"$test_dir/hello-gen.dfy") \
  || fail "hello-lemmaswift standalone gen failed"
grep -Fq "function clamp(" "$test_dir/hello-gen.dfy" \
  || fail "hello-lemmaswift standalone gen did not emit clamp"
(cd "$test_dir/standalone" && "${cli[@]}" check Clamp.swift >"$test_dir/hello-direct.out" 2>&1) \
  || { cat "$test_dir/hello-direct.out" >&2; fail "hello-lemmaswift standalone check failed"; }
grep -Fq "0 errors" "$test_dir/hello-direct.out" \
  || fail "hello-lemmaswift standalone check did not report 0 errors"

# Configured workspace check, freshness, and audit.
(cd "$hello_dir" && "${cli[@]}" check >"$test_dir/hello-ws.out" 2>&1) \
  || { cat "$test_dir/hello-ws.out" >&2; fail "hello-lemmaswift workspace check failed"; }
grep -Fq "0 errors" "$test_dir/hello-ws.out" \
  || fail "hello-lemmaswift workspace check did not report 0 errors"
(cd "$hello_dir" && "${cli[@]}" freshness >"$test_dir/hello-fresh.out" 2>&1) \
  || { cat "$test_dir/hello-fresh.out" >&2; fail "hello-lemmaswift freshness failed"; }
(cd "$hello_dir" && "$dafny_bin" audit Proofs/Core/dfyconfig.toml >"$test_dir/hello-audit.out" 2>&1) \
  || { cat "$test_dir/hello-audit.out" >&2; fail "hello-lemmaswift dafny audit failed"; }
grep -Fq "0 findings" "$test_dir/hello-audit.out" \
  || { cat "$test_dir/hello-audit.out" >&2; fail "hello-lemmaswift audit reported findings"; }

# False postcondition must fail while keeping previous proof artifacts untouched.
cp "$hello_dir/Proofs/Core/Clamp.dfy" "$test_dir/Clamp.dfy.before"
false_line="$(tr -d '\n' < "$hello_dir/false-ensures.swift")"
python3 - "$hello_dir/Sources/Core/Clamp.swift" "$false_line" <<'PY'
import sys
path, replacement = sys.argv[1:3]
src = open(path, encoding="utf-8").read()
target = "//@ ensures \\result >= minimum"
assert target in src, f"missing {target!r} in Clamp.swift"
open(path, "w", encoding="utf-8").write(src.replace(target, replacement, 1))
PY
if (cd "$hello_dir" && "${cli[@]}" check >"$test_dir/hello-false.out" 2>"$test_dir/hello-false.err"); then
  fail "hello-lemmaswift false contract unexpectedly verified"
fi
grep -Fq "staged, not written to disk" "$test_dir/hello-false.err" \
  || { cat "$test_dir/hello-false.err" >&2; fail "hello-lemmaswift failure did not mark staged file"; }
cmp -s "$hello_dir/Proofs/Core/Clamp.dfy" "$test_dir/Clamp.dfy.before" \
  || fail "hello-lemmaswift failed check modified on-disk Clamp.dfy"

# ---------------------------------------------------------------------------
# Tutorial 2: Proving Binary Search
# ---------------------------------------------------------------------------
bsearch_md="$tutorials_dir/binary-search.md"
bsearch_dir="$test_dir/binary-search"
mkdir -p "$bsearch_dir/Sources/SearchCore"

extract_block "$bsearch_md" toml  0 "$bsearch_dir/lemmaswift.toml"
extract_block "$bsearch_md" swift 0 "$bsearch_dir/Sources/SearchCore/BinarySearch.swift"
extract_block "$bsearch_md" swift 1 "$bsearch_dir/fixed-mid.swift"
extract_block "$bsearch_md" text  2 "$bsearch_dir/expected-gen-excerpt.dfy"
extract_block "$bsearch_md" text  3 "$bsearch_dir/authored-theorem.dfy"
extract_block "$bsearch_md" swift 2 "$bsearch_dir/contains-sorted.swift"
extract_block "$bsearch_md" swift 3 "$bsearch_dir/main.swift"

# Step 1: Buggy midpoint (lo + hi) / 2 must be caught as a 64-bit overflow obligation.
if (cd "$bsearch_dir" && "${cli[@]}" check >"$test_dir/bs-bug.out" 2>"$test_dir/bs-bug.err"); then
  fail "binary-search buggy midpoint (lo + hi) / 2 unexpectedly verified"
fi
grep -Fq "staged, not written to disk; Swift: binarySearch" "$test_dir/bs-bug.err" \
  || { cat "$test_dir/bs-bug.err" >&2; fail "binary-search overflow diagnostic missing staged Swift attribution"; }
grep -Fq "<= 9223372036854775807" "$test_dir/bs-bug.err" \
  || { cat "$test_dir/bs-bug.err" >&2; fail "binary-search overflow diagnostic did not pinpoint Int64 upper bound"; }
[[ ! -e "$bsearch_dir/Proofs/SearchCore/BinarySearch.dfy" ]] \
  || fail "binary-search failed initial check wrote on-disk proof artifacts"

# Step 2: Apply the exact fix line from the tutorial and verify + freshness + audit.
fixed_mid="$(tr -d '\n' < "$bsearch_dir/fixed-mid.swift")"
python3 - "$bsearch_dir/Sources/SearchCore/BinarySearch.swift" "$fixed_mid" <<'PY'
import sys
path, replacement = sys.argv[1:3]
src = open(path, encoding="utf-8").read()
target = "    let mid = (lo + hi) / 2"
assert target in src, f"missing {target!r} in BinarySearch.swift"
open(path, "w", encoding="utf-8").write(src.replace(target, replacement, 1))
PY

(cd "$bsearch_dir" && "${cli[@]}" check >"$test_dir/bs-fix.out" 2>&1) \
  || { cat "$test_dir/bs-fix.out" >&2; fail "binary-search fixed check failed"; }
grep -Fq "0 errors" "$test_dir/bs-fix.out" \
  || fail "binary-search fixed check did not report 0 errors"
(cd "$bsearch_dir" && "${cli[@]}" freshness >"$test_dir/bs-fresh1.out" 2>&1) \
  || { cat "$test_dir/bs-fresh1.out" >&2; fail "binary-search freshness failed after fix"; }
(cd "$bsearch_dir" && "$dafny_bin" audit Proofs/SearchCore/dfyconfig.toml >"$test_dir/bs-audit1.out" 2>&1) \
  || { cat "$test_dir/bs-audit1.out" >&2; fail "binary-search audit failed after fix"; }
grep -Fq "0 findings" "$test_dir/bs-audit1.out" \
  || { cat "$test_dir/bs-audit1.out" >&2; fail "binary-search audit reported findings after fix"; }

# Verify that the generated Dafny excerpt quoted in the tutorial matches verbatim.
python3 - "$bsearch_dir/Proofs/SearchCore/BinarySearch.dfy.gen" "$bsearch_dir/expected-gen-excerpt.dfy" <<'PY'
import sys
gen = open(sys.argv[1], encoding="utf-8").read()
excerpt = open(sys.argv[2], encoding="utf-8").read().strip("\n")
if excerpt not in gen:
    sys.stderr.write("ERROR: BinarySearch.dfy.gen no longer contains the excerpt quoted in binary-search.md\n")
    sys.exit(1)
PY

# Step 3: Append the authored uniqueness theorem to BinarySearch.dfy and re-verify + audit.
printf '\n' >> "$bsearch_dir/Proofs/SearchCore/BinarySearch.dfy"
cat "$bsearch_dir/authored-theorem.dfy" >> "$bsearch_dir/Proofs/SearchCore/BinarySearch.dfy"
(cd "$bsearch_dir" && "${cli[@]}" check >"$test_dir/bs-thm.out" 2>&1) \
  || { cat "$test_dir/bs-thm.out" >&2; fail "binary-search authored theorem check failed"; }
grep -Fq "0 errors" "$test_dir/bs-thm.out" \
  || fail "binary-search authored theorem did not report 0 errors"
(cd "$bsearch_dir" && "$dafny_bin" audit Proofs/SearchCore/dfyconfig.toml >"$test_dir/bs-audit2.out" 2>&1) \
  || { cat "$test_dir/bs-audit2.out" >&2; fail "binary-search authored theorem audit failed"; }
grep -Fq "0 findings" "$test_dir/bs-audit2.out" \
  || { cat "$test_dir/bs-audit2.out" >&2; fail "binary-search authored theorem audit reported findings"; }

# Step 4: Append containsSorted to BinarySearch.swift and confirm additions-only preservation.
printf '\n' >> "$bsearch_dir/Sources/SearchCore/BinarySearch.swift"
cat "$bsearch_dir/contains-sorted.swift" >> "$bsearch_dir/Sources/SearchCore/BinarySearch.swift"
(cd "$bsearch_dir" && "${cli[@]}" check >"$test_dir/bs-evolve.out" 2>&1) \
  || { cat "$test_dir/bs-evolve.out" >&2; fail "binary-search containsSorted check failed"; }
grep -Fq "0 errors" "$test_dir/bs-evolve.out" \
  || fail "binary-search containsSorted did not report 0 errors"
(cd "$bsearch_dir" && "${cli[@]}" freshness >"$test_dir/bs-fresh2.out" 2>&1) \
  || { cat "$test_dir/bs-fresh2.out" >&2; fail "binary-search freshness failed after containsSorted"; }
(cd "$bsearch_dir" && "$dafny_bin" audit Proofs/SearchCore/dfyconfig.toml >"$test_dir/bs-audit3.out" 2>&1) \
  || { cat "$test_dir/bs-audit3.out" >&2; fail "binary-search audit failed after containsSorted"; }
grep -Fq "0 findings" "$test_dir/bs-audit3.out" \
  || { cat "$test_dir/bs-audit3.out" >&2; fail "binary-search audit reported findings after containsSorted"; }
grep -Fq "method BinarySearchFindsUniqueIndex(" "$bsearch_dir/Proofs/SearchCore/BinarySearch.dfy" \
  || fail "binary-search regeneration dropped authored theorem BinarySearchFindsUniqueIndex"

# Step 5: Compile and execute the exact Swift source + tutorial harness natively.
swift_flags=()
if command -v xcrun >/dev/null 2>&1; then
  swift_flags+=(-sdk "$(xcrun --show-sdk-path)")
fi
"$swift_bin" "${swift_flags[@]}" "$bsearch_dir/Sources/SearchCore/BinarySearch.swift" "$bsearch_dir/main.swift" -o "$bsearch_dir/search-demo" \
  || fail "binary-search native swiftc compilation failed"
"$bsearch_dir/search-demo" >"$test_dir/bs-run.out" \
  || fail "binary-search native executable failed"
grep -Fq "Native Swift binary search checks passed." "$test_dir/bs-run.out" \
  || fail "binary-search native executable produced unexpected output"

# ---------------------------------------------------------------------------
# Tutorial 3: Get Started — Building an iOS App with an Agent
# ---------------------------------------------------------------------------
ios_md="$repo_root/Docs/GET_STARTED_IOS.md"
ios_dir="$test_dir/ios-agent"
mkdir -p "$ios_dir/Sources/Core"

extract_block "$ios_md" toml  0 "$ios_dir/lemmaswift.toml"
extract_block "$ios_md" swift 0 "$ios_dir/Sources/Core/Budget.swift"

(cd "$ios_dir" && "${cli[@]}" check >"$test_dir/ios-ws.out" 2>&1) \
  || { cat "$test_dir/ios-ws.out" >&2; fail "get-started-ios workspace check failed"; }
grep -Fq "0 errors" "$test_dir/ios-ws.out" \
  || fail "get-started-ios workspace check did not report 0 errors"
(cd "$ios_dir" && "${cli[@]}" freshness >"$test_dir/ios-fresh.out" 2>&1) \
  || { cat "$test_dir/ios-fresh.out" >&2; fail "get-started-ios freshness failed"; }
(cd "$ios_dir" && "$dafny_bin" audit Proofs/Core/dfyconfig.toml >"$test_dir/ios-audit.out" 2>&1) \
  || { cat "$test_dir/ios-audit.out" >&2; fail "get-started-ios dafny audit failed"; }
grep -Fq "0 findings" "$test_dir/ios-audit.out" \
  || { cat "$test_dir/ios-audit.out" >&2; fail "get-started-ios audit reported findings"; }

# Verify for-agents/ skill bundle files exist.
[[ -f "$repo_root/for-agents/AGENTS.md" ]] \
  || fail "for-agents missing AGENTS.md"
[[ -f "$repo_root/for-agents/.agents/skills/lemmaswift/SKILL.md" ]] \
  || fail "for-agents missing .agents/skills/lemmaswift/SKILL.md"

echo "Tutorial checks passed: hello-lemmaswift.md, binary-search.md, and GET_STARTED_IOS.md verified end-to-end (overflow catch, proof, audit, authored theorem preservation, native Swift run)."
