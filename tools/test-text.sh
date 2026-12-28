#!/usr/bin/env bash
set -euo pipefail
tools_dir="$(cd "$(dirname "$0")" && pwd)"
scratch="$(mktemp -d /private/tmp/lemmaswift-text-model.XXXXXX)"
trap 'rm -r "$scratch"' EXIT
swift_driver="$(xcrun --find swiftc)"
swift_lib="$(dirname "$(dirname "$swift_driver")")/lib/swift/host"
"$swift_driver" -sdk "$(xcrun --show-sdk-path)" -swift-version 6 -parse-as-library -I "$swift_lib" -L "$swift_lib" \
  -lSwiftSyntax -lSwiftParser \
  -Xlinker -rpath -Xlinker "$swift_lib" \
  "$tools_dir/src/Core/ir.swift" "$tools_dir/src/Core/builtins.swift" "$tools_dir/src/Core/text.swift" \
  "$tools_dir/fixtures/text-model-tests.swift" -o "$scratch/text-tests"
"$scratch/text-tests" "$scratch"
dafny verify --unicode-char:true --allow-warnings "$scratch/asciiNoCR.dfy"
dafny verify --unicode-char:true "$scratch/opaque.dfy"
audit_out="$(dafny audit --unicode-char:true "$scratch/opaque.dfy")"
echo "$audit_out" | grep -Fq "Dafny auditor completed with 0 findings" || {
  echo "$audit_out" >&2
  echo "ERROR: opaque.dfy produced audit findings" >&2
  exit 1
}

if [[ -n "${LEMMASWIFT:-}" ]]; then
  cli=("$LEMMASWIFT")
elif [[ -x "$tools_dir/.build/debug/lemmaswift" ]]; then
  cli=("$tools_dir/.build/debug/lemmaswift")
else
  cli=(swift run --package-path "$tools_dir" --quiet lemmaswift)
fi

mkdir -p "$scratch/ws/Sources/OpaqueMod"
cat > "$scratch/ws/lemmaswift.toml" <<'EOF'
version = 1

[[modules]]
name = "OpaqueMod"
sourceRoot = "Sources/OpaqueMod"
proofRoot = "Proofs/OpaqueMod"
integerModel = "mathematical"
textProfile = "opaque"
EOF

cat > "$scratch/ws/Sources/OpaqueMod/Opaque.swift" <<'EOF'
//@ verify
//@ pure
//@ ensures \result == true
func nfcEqual() -> Bool {
  return "caf\u{00E9}" == "cafe\u{0301}"
}

//@ verify
//@ pure
//@ ensures \result == false
func smartQuoteNonEmpty() -> Bool {
  let s = "“一期一会” — ✨"
  return s.isEmpty
}

//@ verify
//@ pure
//@ ensures \result == tags.contains("caf\u{00E9}")
func hasCafeTag(_ tags: Set<String>) -> Bool {
  return tags.contains("cafe\u{0301}")
}

//@ verify
//@ pure
//@ ensures \result == list.contains("✨")
func hasSparkle(_ list: [String]) -> Bool {
  return list.contains("✨")
}
EOF

"${cli[@]}" check --config "$scratch/ws/lemmaswift.toml"
dafny audit "$scratch/ws/Proofs/OpaqueMod/dfyconfig.toml" | grep -Fq "Dafny auditor completed with 0 findings"

for bad in \
  'func f(_ s: String) -> Int { s.count }' \
  'func f(_ a: String, _ b: String) -> String { a + b }' \
  'func f(_ s: String) -> Bool { s.hasPrefix("a") }' \
  'func f(_ s: String) -> Bool { s.hasSuffix("a") }'; do
  cat > "$scratch/ws/Sources/OpaqueMod/Opaque.swift" <<EOF
//@ verify
$bad
EOF
  if "${cli[@]}" gen --config "$scratch/ws/lemmaswift.toml" >/dev/null 2>"$scratch/bad.err"; then
    echo "ERROR: opaque profile accepted disallowed operation: $bad" >&2
    exit 1
  fi
  grep -Fq "is not modeled by the opaque text profile" "$scratch/bad.err" || {
    cat "$scratch/bad.err" >&2
    echo "ERROR: unexpected refusal diagnostic for: $bad" >&2
    exit 1
  }
done
echo "End-to-end opaque text profile checks passed (Unicode NFC, emoji, Set/Array, 0 audit findings, fail-closed .count/+/.hasPrefix/.hasSuffix)."

cat > "$scratch/long_ascii_literal.swift" <<'EOF'
//@ verify
//@ pure
//@ ensures \result.count == 79
func longAsciiMessage() -> String {
  return "Pairing V2 native joiner currently supports only native or 3party recovery code"
}
EOF
"${cli[@]}" check "$scratch/long_ascii_literal.swift"
echo "Long asciiNoCR string literal check passed."
