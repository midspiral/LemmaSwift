#!/usr/bin/env bash
set -euo pipefail

tools_dir="$(cd "$(dirname "$0")" && pwd)"
export LEMMASWIFT_DAFNY="${LEMMASWIFT_DAFNY:-$(command -v dafny)}"
if [[ -n "${LEMMASWIFT:-}" ]]; then
  cli=("$LEMMASWIFT")
else
  cli=(swift run --package-path "$tools_dir" --quiet lemmaswift)
fi

tmp="$(mktemp -d /tmp/lemmaswift-radix-closures.XXXXXX)"
trap 'rm -rf "$tmp"' EXIT

# 1. Positive end-to-end verification (asciiNoCR + swiftChecked)
"${cli[@]}" check "$tools_dir/fixtures/radix-closures.swift"

# 2. Negative: variable radix inside compactMap closure rejected fail-closed
cat > "$tmp/bad-closure-radix.swift" <<'EOF'
//@ verify
func f(_ s: String, _ r: Int) -> [Int] {
  s.compactMap { ch in Int(String(ch), radix: r) }
}
EOF
if "${cli[@]}" check "$tmp/bad-closure-radix.swift" >/dev/null 2>&1; then
  echo "ERROR: variable radix inside compactMap closure unexpectedly accepted" >&2
  exit 1
fi

# 3. Negative: out-of-range radix (37) rejected by Dafny precondition assertion
cat > "$tmp/bad-radix-range.swift" <<'EOF'
//@ verify
func f(_ s: String) -> Int? {
  Int(s, radix: 37)
}
EOF
if "${cli[@]}" check "$tmp/bad-radix-range.swift" >/dev/null 2>&1; then
  echo "ERROR: radix 37 unexpectedly verified" >&2
  exit 1
fi

# 4. Negative: String.uppercased() rejected under opaque text profile
mkdir -p "$tmp/opaque-ws/src" "$tmp/opaque-ws/proofs"
cat > "$tmp/opaque-ws/src/Upper.swift" <<'EOF'
//@ verify
func f(_ s: String) -> String { s.uppercased() }
EOF
cat > "$tmp/opaque-ws/lemmaswift.toml" <<'EOF'
version = 1
[[modules]]
name = "OpaqueUpper"
sourceRoot = "src"
proofRoot = "proofs"
integerModel = "swiftChecked"
textProfile = "opaque"
sources = ["Upper.swift"]
EOF
if "${cli[@]}" check --config "$tmp/opaque-ws/lemmaswift.toml" >/dev/null 2>&1; then
  echo "ERROR: String.uppercased() unexpectedly accepted under opaque profile" >&2
  exit 1
fi

# 5. Negative: recursive local function rejected fail-closed
cat > "$tmp/bad-rec-local.swift" <<'EOF'
//@ verify
func f(_ n: Int) -> Int {
  func rec(_ k: Int) -> Int {
    if k <= 0 { return 0 }
    return rec(k - 1)
  }
  return rec(n)
}
EOF
if "${cli[@]}" check "$tmp/bad-rec-local.swift" >/dev/null 2>&1; then
  echo "ERROR: recursive local function unexpectedly accepted" >&2
  exit 1
fi

# 6. Negative: capturing local function rejected fail-closed
cat > "$tmp/bad-cap-local.swift" <<'EOF'
//@ verify
func f(_ n: Int) -> Int {
  let captured = n
  func helper() -> Int { return captured }
  return helper()
}
EOF
if "${cli[@]}" check "$tmp/bad-cap-local.swift" >/dev/null 2>&1; then
  echo "ERROR: capturing local function unexpectedly accepted" >&2
  exit 1
fi

# 7. Negative: mismatched String.Index across distinct strings rejected by Dafny
cat > "$tmp/bad-index-source.swift" <<'EOF'
//@ verify
func f(_ a: String, _ b: String) -> String {
  let i = a.endIndex
  return String(b[..<i])
}
EOF
if "${cli[@]}" check "$tmp/bad-index-source.swift" >/dev/null 2>&1; then
  echo "ERROR: cross-string String.Index misuse unexpectedly verified" >&2
  exit 1
fi

echo "Radix/closure/local-func/String.Index tests passed: positive suite and 6 negative checks."
