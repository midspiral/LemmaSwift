#!/usr/bin/env bash
set -euo pipefail

# Independent Swift-vs-Dafny Differential Conformance Oracle (EN-17)
#
# Grounds LemmaSwift's semantic models directly against compiled Apple Swift execution:
#   Part 1: Value conformance — runs the EXACT SAME Swift file through both
#           (a) `lemmaswift check` (Dafny 4.11 + Z3) and
#           (b) `swiftc` native execution.
#   Part 2: Opaque Unicode NFC conformance — checks Swift == Dafny on canonical NFC strings.
#   Part 3: Trap conformance — verifies that real Swift runtime traps (SIGTRAP / signal 5)
#           are rejected by Dafny verification on the exact same Swift code.
#   Part 4: Anti-vacuity mutation check — verifies flipping a concrete postcondition
#           breaks BOTH compiled Swift execution and Dafny verification.

tools_dir="$(cd "$(dirname "$0")" && pwd)"
export LEMMASWIFT_DAFNY="${LEMMASWIFT_DAFNY:-$(command -v dafny)}"
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-/tmp/clang-cache}"
export SWIFT_MODULECACHE_PATH="${SWIFT_MODULECACHE_PATH:-/tmp/clang-cache}"
mkdir -p "$CLANG_MODULE_CACHE_PATH"

if [[ -n "${LEMMASWIFT:-}" ]]; then
  cli=("$LEMMASWIFT")
elif [[ -x "$tools_dir/.build/debug/lemmaswift" ]]; then
  cli=("$tools_dir/.build/debug/lemmaswift")
else
  cli=(swift run --package-path "$tools_dir" --quiet lemmaswift)
fi

swiftc_bin="${SWIFT_EXEC:-$(xcrun --find swiftc)}"
sdk_path="$(xcrun --show-sdk-path)"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/lemmaswift-conformance.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT

echo "==> [1/4] Value conformance: LemmaSwift + Dafny vs. native Swift 6 execution"
oracle="$tools_dir/fixtures/conformance-oracle.swift"
"${cli[@]}" check "$oracle"
"$swiftc_bin" -sdk "$sdk_path" -swift-version 6 -parse-as-library -DRUN_CONFORMANCE_MAIN \
  "$oracle" -o "$tmp/conformance-oracle"
"$tmp/conformance-oracle" | grep -Fq "SWIFT_RUNTIME_VALUE_CONFORMANCE_PASS"

echo "==> [2/4] Opaque Unicode NFC conformance: Swift runtime vs. Dafny opaque profile"
mkdir -p "$tmp/opaque-ws/Sources/OpaqueConf"
cat > "$tmp/opaque-ws/lemmaswift.toml" <<'EOF'
version = 1

[[modules]]
name = "OpaqueConf"
sourceRoot = "Sources/OpaqueConf"
proofRoot = "Proofs/OpaqueConf"
integerModel = "swiftChecked"
textProfile = "opaque"
EOF
cat > "$tmp/opaque-ws/Sources/OpaqueConf/UnicodeConf.swift" <<'EOF'
//@ verify
//@ ensures \result == true
func witnessOpaqueNFC() -> Bool {
  let precomposed = "caf\u{00E9}"
  let decomposed = "cafe\u{0301}"
  let set: Set<String> = [precomposed]
  let map: [String: Int] = [precomposed: 7]
  return (precomposed == decomposed)
    && set.contains(decomposed)
    && map[decomposed] == 7
    && !precomposed.isEmpty
}
#if RUN_OPAQUE_MAIN
@main struct OpaqueMain {
  static func main() {
    precondition(witnessOpaqueNFC(), "opaque NFC runtime mismatch")
    print("SWIFT_RUNTIME_OPAQUE_NFC_PASS")
  }
}
#endif
EOF
"${cli[@]}" check --config "$tmp/opaque-ws/lemmaswift.toml"
"$swiftc_bin" -sdk "$sdk_path" -swift-version 6 -parse-as-library -DRUN_OPAQUE_MAIN \
  "$tmp/opaque-ws/Sources/OpaqueConf/UnicodeConf.swift" -o "$tmp/opaque-conf"
"$tmp/opaque-conf" | grep -Fq "SWIFT_RUNTIME_OPAQUE_NFC_PASS"

echo "==> [3/4] Trap conformance: Swift child-process SIGTRAP (signal 5) + Dafny rejection"
check_trap_pair() {
  local name="$1"
  local file="$tmp/trap_$name.swift"
  cat > "$file"

  # (a) Compile and execute in a child process; require exact SIGTRAP (signal 5 -> exit 133).
  "$swiftc_bin" -sdk "$sdk_path" -swift-version 6 -parse-as-library -DRUN_TRAP_MAIN \
    "$file" -o "$tmp/trap_$name"
  local run_rc=0
  "$tmp/trap_$name" >/dev/null 2>&1 || run_rc=$?
  if [[ "$run_rc" -ne 133 && "$run_rc" -ne 132 ]]; then
    echo "ERROR: trap case '$name' did not trap at Swift runtime (exit=$run_rc, expected SIGTRAP 133 / SIGILL 132)" >&2
    exit 1
  fi

  # (b) Verify with LemmaSwift; require Dafny verification rejection (exit 1 with Dafny error).
  local ver_out=""
  local ver_rc=0
  ver_out="$("${cli[@]}" check "$file" 2>&1)" || ver_rc=$?
  if [[ "$ver_rc" -ne 1 ]] || ! printf '%s\n' "$ver_out" | grep -Fq "Dafny program verifier finished with"; then
    echo "ERROR: trap case '$name' was not rejected by Dafny (rc=$ver_rc):" >&2
    printf '%s\n' "$ver_out" >&2
    exit 1
  fi
  echo "  TRAP CONFORMANCE OK: $name (Swift exit=$run_rc, Dafny rejected)"
}

check_trap_pair int_add_overflow <<'EOF'
//@ verify
//@ requires x == Int.max
func badAdd(_ x: Int) -> Int { x + 1 }
#if RUN_TRAP_MAIN
@main struct M { static func main() { _ = badAdd(Int.max) } }
#endif
EOF

check_trap_pair int_min_div_neg1 <<'EOF'
//@ verify
//@ requires x == Int.min && y == -1
func badDiv(_ x: Int, _ y: Int) -> Int { x / y }
#if RUN_TRAP_MAIN
@main struct M { static func main() { _ = badDiv(Int.min, -1) } }
#endif
EOF

check_trap_pair int_div_zero <<'EOF'
//@ verify
//@ requires x == 1 && y == 0
func badDivZero(_ x: Int, _ y: Int) -> Int { x / y }
#if RUN_TRAP_MAIN
@main struct M { static func main() { _ = badDivZero(1, 0) } }
#endif
EOF

check_trap_pair int_min_rem_neg1 <<'EOF'
//@ verify
//@ requires x == Int.min && y == -1
func badRem(_ x: Int, _ y: Int) -> Int { x % y }
#if RUN_TRAP_MAIN
@main struct M { static func main() { _ = badRem(Int.min, -1) } }
#endif
EOF

check_trap_pair data_slice_zero_index <<'EOF'
import Foundation
//@ verify
func badSliceRead() -> UInt8 {
  let d = Data([10, 20, 30])[1..<3]
  return d[0]
}
#if RUN_TRAP_MAIN
@main struct M { static func main() { _ = badSliceRead() } }
#endif
EOF

check_trap_pair data_slice_empty_oob <<'EOF'
import Foundation
//@ verify
func badEmptySlice() -> Data {
  let s = Data([10, 20, 30])[1..<3]
  return s[0..<0]
}
#if RUN_TRAP_MAIN
@main struct M { static func main() { _ = badEmptySlice() } }
#endif
EOF

check_trap_pair data_slice_insert_oob <<'EOF'
import Foundation
//@ verify
func badSliceInsert() -> Data {
  var d = Data([10, 20, 30])[1..<3]
  d.insert(99, at: 0)
  return d
}
#if RUN_TRAP_MAIN
@main struct M { static func main() { _ = badSliceInsert() } }
#endif
EOF

check_trap_pair assert_eager_line_underflow <<'EOF'
//@ verify
//@ requires x == 0
func badAssertLine(_ x: UInt) -> Int {
  assert(true, "unused", line: x - 1)
  return 1
}
#if RUN_TRAP_MAIN
@main struct M { static func main() { _ = badAssertLine(0) } }
#endif
EOF

check_trap_pair init_default_eval_before_early_return <<'EOF'
//@ verify
//@ ensures \result == Int.max
func maxVal() -> Int { Int.max }
struct BadInit {
  var x: Int = maxVal() + 1
  //@ verify
  //@ requires skip == true
  init?(skip: Bool) {
    if skip { return nil }
    self.x = 0
  }
}
#if RUN_TRAP_MAIN
@main struct M { static func main() { _ = BadInit(skip: true) } }
#endif
EOF

check_trap_pair forced_unwrap_nil <<'EOF'
//@ verify
//@ requires x == nil
func badUnwrap(_ x: Int?) -> Int { x! }
#if RUN_TRAP_MAIN
@main struct M { static func main() { _ = badUnwrap(nil) } }
#endif
EOF

check_trap_pair substring_stale_copy_index <<'EOF'
//@ verify
func badSubstringIndex() -> Character {
  let full = "xxabc"
  let idx2 = full.index(full.startIndex, offsetBy: 2)
  let sub: Substring = full[idx2...]
  let copy: String = String(sub)
  return sub[copy.startIndex]
}
#if RUN_TRAP_MAIN
@main struct M { static func main() { _ = badSubstringIndex() } }
#endif
EOF

check_trap_pair string_index_offset_oob <<'EOF'
//@ verify
func badStringIndexOffset() -> Int {
  let s = "abc"
  let _ = s.index(s.startIndex, offsetBy: 99)
  return 0
}
#if RUN_TRAP_MAIN
@main struct M { static func main() { _ = badStringIndexOffset() } }
#endif
EOF

check_trap_pair array_start_index_oob_receiver <<'EOF'
//@ verify
func badArrayStartIndex() -> Int {
  let rows: [[Int]] = []
  return rows[0].startIndex
}
#if RUN_TRAP_MAIN
@main struct M { static func main() { _ = badArrayStartIndex() } }
#endif
EOF

check_trap_pair array_distance_oob_receiver <<'EOF'
//@ verify
func badArrayDistance() -> Int {
  let rows: [[Int]] = []
  return rows[0].distance(from: 0, to: 1)
}
#if RUN_TRAP_MAIN
@main struct M { static func main() { _ = badArrayDistance() } }
#endif
EOF

check_trap_pair array_index_offset_oob_receiver <<'EOF'
//@ verify
func badArrayIndexOffset() -> Int {
  let rows: [[Int]] = []
  return rows[0].index(0, offsetBy: 1)
}
#if RUN_TRAP_MAIN
@main struct M { static func main() { _ = badArrayIndexOffset() } }
#endif
EOF

check_trap_pair array_index_after_oob_receiver <<'EOF'
//@ verify
func badArrayIndexAfter() -> Int {
  let rows: [[Int]] = []
  return rows[0].index(after: 0)
}
#if RUN_TRAP_MAIN
@main struct M { static func main() { _ = badArrayIndexAfter() } }
#endif
EOF

check_trap_pair foreach_return_reaches_fatal_error <<'EOF'
//@ verify
func badForEachReturn() -> Int {
  [1].forEach { v in return }
  fatalError()
}
#if RUN_TRAP_MAIN
@main struct M { static func main() { _ = badForEachReturn() } }
#endif
EOF

check_trap_pair array_distance_from_trap_before_to_throw <<'EOF'
enum E: Error { case stop }
//@ verify
//@ pure
func stopNow() throws(E) -> Int { throw E.stop }
//@ verify
//@ requires x == 0
func badDistanceOrder(_ a: [Int], _ x: Int) throws(E) -> Int {
  return a.distance(from: 1 / x, to: try stopNow())
}
#if RUN_TRAP_MAIN
@main struct M { static func main() { _ = try? badDistanceOrder([1, 2], 0) } }
#endif
EOF

check_trap_pair closed_range_is_empty_oob_receiver <<'EOF'
//@ verify
func badClosedRangeEmpty() -> Bool {
  let rows: [Int] = []
  return (rows[0]...5).isEmpty
}
#if RUN_TRAP_MAIN
@main struct M { static func main() { _ = badClosedRangeEmpty() } }
#endif
EOF

check_trap_pair data_capacity_oob_arg <<'EOF'
import Foundation
//@ verify
func badDataCapacity() -> Data {
  let rows: [Int] = []
  return Data(capacity: rows[0])
}
#if RUN_TRAP_MAIN
@main struct M { static func main() { _ = badDataCapacity() } }
#endif
EOF

check_trap_pair array_reserve_capacity_oob_arg <<'EOF'
//@ verify
func badReserveCapacity() -> [Int] {
  var b: [Int] = []
  let rows: [Int] = []
  b.reserveCapacity(rows[0])
  return b
}
#if RUN_TRAP_MAIN
@main struct M { static func main() { _ = badReserveCapacity() } }
#endif
EOF

check_trap_pair short_circuit_lhs_trap <<'EOF'
//@ verify
//@ requires x == 0
func badShortCircuit(_ x: Int) -> Bool {
  return ((1 / x) > 0) && (x != 0)
}
#if RUN_TRAP_MAIN
@main struct M { static func main() { _ = badShortCircuit(0) } }
#endif
EOF

check_trap_pair inverted_range <<'EOF'
//@ verify
//@ requires lo == 5 && hi == 3
func badRange(_ lo: Int, _ hi: Int) -> Range<Int> { lo..<hi }
#if RUN_TRAP_MAIN
@main struct M { static func main() { _ = badRange(5, 3) } }
#endif
EOF

check_trap_pair int_parse_bad_radix <<'EOF'
//@ verify
//@ requires r == 1
func badRadix(_ r: Int) -> Int? { Int("10", radix: r) }
#if RUN_TRAP_MAIN
@main struct M { static func main() { _ = badRadix(1) } }
#endif
EOF

check_trap_pair dict_dup_sliced_data_key <<'EOF'
import Foundation
//@ verify
func badDupSlicedDataDict() -> [Data: Int] {
  let base = Data([0, 7, 7])
  let s1 = base[1..<2]
  let s2 = base[2..<3]
  //@ assert s1 == s2
  return [s1: 1, s2: 2]
}
#if RUN_TRAP_MAIN
@main struct M { static func main() { _ = badDupSlicedDataDict() } }
#endif
EOF

check_trap_pair set_data_insert_existing_start_index <<'EOF'
import Foundation
//@ verify
func badSetDataInsertIndex() -> UInt8 {
  let base = Data([0, 7, 7, 9])
  let s1 = base[1..<2]
  let s2 = base[2..<3]
  //@ assert s1 == s2
  var set: Set<Data> = [s1]
  let ins = set.insert(s2)
  return ins.memberAfterInsert[2]
}
#if RUN_TRAP_MAIN
@main struct M { static func main() { _ = badSetDataInsertIndex() } }
#endif
EOF

check_trap_pair set_data_remove_existing_start_index <<'EOF'
import Foundation
//@ verify
func badSetDataRemoveIndex() -> UInt8 {
  let base = Data([0, 7, 7, 9])
  let s1 = base[1..<2]
  let s2 = base[2..<3]
  //@ assert s1 == s2
  var set: Set<Data> = [s1]
  let opt = set.remove(s2)
  //@ assert opt != nil
  return opt![2]
}
#if RUN_TRAP_MAIN
@main struct M { static func main() { _ = badSetDataRemoveIndex() } }
#endif
EOF

check_trap_pair array_drop_first_neg <<'EOF'
//@ verify
//@ requires n == -1
func badDropFirst(_ n: Int) -> [Int] { Array([1, 2].dropFirst(n)) }
#if RUN_TRAP_MAIN
@main struct M { static func main() { _ = badDropFirst(-1) } }
#endif
EOF

check_trap_pair data_remove_first_neg <<'EOF'
import Foundation
//@ verify
//@ requires n == -1
func badDataRemoveFirst(_ n: Int) -> Data {
  var d = Data([10, 20])
  d.removeFirst(n)
  return d
}
#if RUN_TRAP_MAIN
@main struct M { static func main() { _ = badDataRemoveFirst(-1) } }
#endif
EOF

check_trap_pair uint8_convert_overflow <<'EOF'
//@ verify
//@ requires x == 256
func badUInt8(_ x: Int) -> UInt8 { UInt8(x) }
#if RUN_TRAP_MAIN
@main struct M { static func main() { _ = badUInt8(256) } }
#endif
EOF

check_trap_pair uint8_advanced_overflow <<'EOF'
//@ verify
//@ requires x == 255
func badUInt8Adv(_ x: UInt8) -> UInt8 { x.advanced(by: 1) }
#if RUN_TRAP_MAIN
@main struct M { static func main() { _ = badUInt8Adv(255) } }
#endif
EOF

check_trap_pair empty_range_random <<'EOF'
//@ verify
func badEmptyRandom() -> Int {
  let r = 5..<5
  return Int.random(in: r)
}
#if RUN_TRAP_MAIN
@main struct M { static func main() { _ = badEmptyRandom() } }
#endif
EOF

check_trap_pair inverted_closed_range <<'EOF'
//@ verify
//@ requires lo == 5 && hi == 3
func badClosedRange(_ lo: Int, _ hi: Int) -> ClosedRange<Int> { lo...hi }
#if RUN_TRAP_MAIN
@main struct M { static func main() { _ = badClosedRange(5, 3) } }
#endif
EOF

check_trap_pair for_closed_range_inverted_by_one <<'EOF'
//@ verify
//@ requires lo == 5 && hi == 4
func badForClosedRange(_ lo: Int, _ hi: Int) -> Int {
  var s = 0
  for i in lo...hi { s = s + i }
  return s
}
#if RUN_TRAP_MAIN
@main struct M { static func main() { _ = badForClosedRange(5, 4) } }
#endif
EOF

check_trap_pair int_intermediate_add_overflow <<'EOF'
//@ verify
//@ requires x == Int.max
func badIntermediateAdd(_ x: Int) -> Int { (x + 1) - 1 }
#if RUN_TRAP_MAIN
@main struct M { static func main() { _ = badIntermediateAdd(Int.max) } }
#endif
EOF

check_trap_pair uint8_intermediate_add_overflow <<'EOF'
//@ verify
//@ requires x == 255
func badIntermediateUInt8Add(_ x: UInt8) -> UInt8 { (x + 1) - 1 }
#if RUN_TRAP_MAIN
@main struct M { static func main() { _ = badIntermediateUInt8Add(255) } }
#endif
EOF

check_trap_pair substring_index_offset_stale_copy <<'EOF'
//@ verify
func badSubstringOffsetStale() -> Int {
  let full = "xxabc"
  let i2 = full.index(full.startIndex, offsetBy: 2)
  let sub: Substring = full[i2...]
  let copy: String = String(sub)
  let _ = sub.index(copy.startIndex, offsetBy: 1)
  return 0
}
#if RUN_TRAP_MAIN
@main struct M { static func main() { _ = badSubstringOffsetStale() } }
#endif
EOF

check_trap_pair substring_slice_prefix_stale_copy <<'EOF'
//@ verify
func badSubstringPrefixStale() -> Substring {
  let full = "xxabc"
  let i2 = full.index(full.startIndex, offsetBy: 2)
  let sub: Substring = full[i2...]
  let copy: String = String(sub)
  return sub[..<copy.startIndex]
}
#if RUN_TRAP_MAIN
@main struct M { static func main() { _ = badSubstringPrefixStale() } }
#endif
EOF

check_trap_pair substring_slice_range_stale_copy <<'EOF'
//@ verify
func badSubstringRangeStale() -> Substring {
  let full = "xxabc"
  let i2 = full.index(full.startIndex, offsetBy: 2)
  let sub: Substring = full[i2...]
  let copy: String = String(sub)
  return sub[copy.startIndex..<sub.endIndex]
}
#if RUN_TRAP_MAIN
@main struct M { static func main() { _ = badSubstringRangeStale() } }
#endif
EOF

echo "==> [4/4] Anti-vacuity mutation checks: false specs rejected by BOTH Swift & Dafny"
check_false_spec() {
  local name="$1"
  local file="$tmp/mut_$name.swift"
  cat > "$file"
  "$swiftc_bin" -sdk "$sdk_path" -swift-version 6 -parse-as-library -DRUN_MUT_MAIN \
    "$file" -o "$tmp/mut_$name"
  local run_rc=0
  "$tmp/mut_$name" >/dev/null 2>&1 || run_rc=$?
  if [[ "$run_rc" -eq 0 ]]; then
    echo "ERROR: mutation '$name' unexpectedly passed Swift runtime!" >&2
    exit 1
  fi
  local ver_out=""
  local ver_rc=0
  ver_out="$("${cli[@]}" check "$file" 2>&1)" || ver_rc=$?
  if [[ "$ver_rc" -ne 1 ]] || ! printf '%s\n' "$ver_out" | grep -Fq "Dafny program verifier finished with"; then
    echo "ERROR: mutation '$name' was not rejected by Dafny (rc=$ver_rc)!" >&2
    printf '%s\n' "$ver_out" >&2
    exit 1
  fi
  echo "  ANTI-VACUITY OK: $name (rejected by both Swift exit=$run_rc and Dafny)"
}

check_false_spec wrong_truncating_div <<'EOF'
//@ verify
//@ ensures \result == -4
func f() -> Int { (-7) / 2 }
#if RUN_MUT_MAIN
@main struct M { static func main() { precondition(f() == -4) } }
#endif
EOF

check_false_spec wrong_data_insert_start_index <<'EOF'
import Foundation
//@ verify
//@ ensures \result == 0
func f() -> Int {
  var d = Data([10, 20, 30])[1..<3]
  d.insert(99, at: 1)
  return d.startIndex
}
#if RUN_MUT_MAIN
@main struct M { static func main() { precondition(f() == 0) } }
#endif
EOF

check_false_spec wrong_substring_same_start <<'EOF'
//@ verify
//@ ensures \result == true
func sameStart() -> Bool {
  let s = "aa"
  let first = s.prefix(1)
  var second = s.dropFirst()
  let equal = first.startIndex == second.startIndex
  second = first
  return equal
}
#if RUN_MUT_MAIN
@main struct M { static func main() { precondition(sameStart() == true) } }
#endif
EOF

echo "ALL SWIFT-VS-DAFNY CONFORMANCE ORACLE CHECKS PASSED!"
