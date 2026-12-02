#!/usr/bin/env bash
set -euo pipefail

tools_dir="$(cd "$(dirname "$0")" && pwd)"
export LEMMASWIFT_DAFNY="${LEMMASWIFT_DAFNY:-$(command -v dafny)}"
if [[ -n "${LEMMASWIFT:-}" ]]; then
  cli=("$LEMMASWIFT")
else
  cli=(swift run --package-path "$tools_dir" --quiet lemmaswift)
fi

tmp="$(mktemp -d /tmp/lemmaswift-b18.XXXXXX)"
trap 'rm -rf "$tmp"' EXIT

# 1. Positive end-to-end verification (asciiNoCR + swiftChecked)
"${cli[@]}" check "$tools_dir/fixtures/ls-b18.swift"

# 2. Negative: false contract on tuple-switch combine (invalid + fullyValid != fullyValid)
cat > "$tmp/bad-combine.swift" <<'EOF'
enum V<E> { case ok; case bad(E) }
extension V where E == Void {
  //@ verify
  //@ ensures switch \result { case .ok: true; case .bad: false }
  func combine(_ other: Self) -> Self {
    switch (self, other) {
    case (.bad, _), (_, .bad): return .bad(())
    default: return .ok
    }
  }
}
EOF
if "${cli[@]}" check "$tmp/bad-combine.swift" >/dev/null 2>&1; then
  echo "ERROR: false tuple-switch contract unexpectedly verified" >&2
  exit 1
fi

# 3. Negative: false contract on UInt8("256")
cat > "$tmp/bad-parse.swift" <<'EOF'
//@ verify
//@ ensures \result != nil
func parseOverflow() -> UInt8? {
  UInt8("256")
}
EOF
if "${cli[@]}" check "$tmp/bad-parse.swift" >/dev/null 2>&1; then
  echo "ERROR: false UInt8(\"256\") != nil contract unexpectedly verified" >&2
  exit 1
fi

# 4. Negative: unsupported constrained extension (where T: Comparable) rejected fail-closed
cat > "$tmp/bad-ext.swift" <<'EOF'
struct Box<T> { let v: T }
extension Box where T: Comparable {
  //@ verify
  func isLess(_ other: Box<T>) -> Bool { v < other.v }
}
EOF
if "${cli[@]}" check "$tmp/bad-ext.swift" >/dev/null 2>&1; then
  echo "ERROR: unsupported Comparable constrained extension unexpectedly accepted" >&2
  exit 1
fi

# 5. Negative: asciiNoCR-only Int(str) rejected under opaque text profile
mkdir -p "$tmp/opaque-ws/src" "$tmp/opaque-ws/proofs"
cat > "$tmp/opaque-ws/src/Parse.swift" <<'EOF'
//@ verify
func parse(_ s: String) -> Int? { Int(s) }
EOF
cat > "$tmp/opaque-ws/lemmaswift.toml" <<'EOF'
version = 1
[[modules]]
name = "OpaqueParse"
sourceRoot = "src"
proofRoot = "proofs"
integerModel = "swiftChecked"
textProfile = "opaque"
sources = ["Parse.swift"]
EOF
if "${cli[@]}" check --config "$tmp/opaque-ws/lemmaswift.toml" >/dev/null 2>&1; then
  echo "ERROR: Int(String) unexpectedly accepted under opaque text profile" >&2
  exit 1
fi

echo "LS-B18 tests passed: constrained extensions, Void generic arg, tuple switch, if case, Set.formUnion, String.starts/prefix/reversed/parseInt, and 4 negative checks."
