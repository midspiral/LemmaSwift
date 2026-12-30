#!/usr/bin/env bash
set -euo pipefail

shard_index=1
shard_total=1
while [[ $# -gt 0 ]]; do
  case "$1" in
    --shard)
      if [[ $# -lt 2 || "$2" != */* ]]; then
        echo "Usage: $0 [--shard K/N]" >&2
        exit 2
      fi
      shard_index="${2%%/*}"
      shard_total="${2##*/}"
      if ! [[ "$shard_index" =~ ^[1-9][0-9]*$ && "$shard_total" =~ ^[1-9][0-9]*$ ]] \
         || (( shard_index < 1 || shard_index > shard_total )); then
        echo "ERROR: invalid shard '$2' (expected K/N with 1 <= K <= N)" >&2
        exit 2
      fi
      shift 2
      ;;
    *)
      echo "Usage: $0 [--shard K/N]" >&2
      exit 2
      ;;
  esac
done

tools_dir="$(cd "$(dirname "$0")" && pwd)"
export LEMMASWIFT_DAFNY="${LEMMASWIFT_DAFNY:-$(command -v dafny)}"
if [[ -n "${LEMMASWIFT:-}" ]]; then
  cli_bin="$LEMMASWIFT"
else
  swift build --package-path "$tools_dir" >/dev/null
  bin_dir="$(swift build --package-path "$tools_dir" --show-bin-path)"
  cli_bin="$bin_dir/lemmaswift"
fi
cli=("$cli_bin")

if [[ -n "${LEMMASWIFT_SOUNDNESS_JOBS:-}" ]]; then
  soundness_jobs="$LEMMASWIFT_SOUNDNESS_JOBS"
elif (( shard_total > 1 )); then
  soundness_jobs=1
else
  ncpu="$(sysctl -n hw.ncpu 2>/dev/null || nproc 2>/dev/null || echo 4)"
  soundness_jobs=$(( ncpu < 8 ? ncpu : 8 ))
fi

tmp="$(mktemp -d /tmp/lemmaswift-soundness.XXXXXX)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/cases"
: > "$tmp/queue.nul"
case_seq=0
queued_count=0
sync_count=0

check_failure_status() {
  local name="$1"
  local rc="$2"
  local out="$3"
  if [[ "$rc" -eq 0 ]]; then
    echo "ERROR: soundness regression — '$name' unexpectedly verified!" >&2
    printf '%s\n' "$out" >&2
    exit 1
  fi
  if [[ "$rc" -ge 128 ]]; then
    echo "ERROR: '$name' terminated abnormally with signal exit code $rc:" >&2
    printf '%s\n' "$out" >&2
    exit 1
  fi
  if [[ "$rc" -ne 1 ]]; then
    echo "ERROR: '$name' exited with unexpected status $rc (expected 1):" >&2
    printf '%s\n' "$out" >&2
    exit 1
  fi
}

enqueue_single_case() {
  local kind="$1"
  local name="$2"
  local pattern="$3"
  case_seq=$((case_seq + 1))
  if (( (case_seq - 1) % shard_total != (shard_index - 1) )); then
    cat >/dev/null
    return 0
  fi
  local dir="$tmp/cases/$case_seq"
  mkdir -p "$dir"
  printf '%s' "$kind" > "$dir/kind"
  printf '%s' "$name" > "$dir/name"
  printf '%s' "$pattern" > "$dir/pattern"
  cat > "$dir/input.swift"
  printf '%s\0' "$dir" >> "$tmp/queue.nul"
  queued_count=$((queued_count + 1))
}

# Expect a Swift program to pass swiftc + translation and fail during Dafny verification
# with a specific proof-obligation diagnostic.
expect_dafny_fail() {
  enqueue_single_case "dafny_fail" "$1" "$2"
}

# Expect a Swift program to be rejected before Dafny verification (CLI / translator / compiler gate)
# with a specific diagnostic.
expect_cli_fail() {
  enqueue_single_case "cli_fail" "$1" "$2"
}

expect_pass() {
  enqueue_single_case "pass" "$1" ""
}

expect_ws_fail_matching() {
  if (( shard_index != 1 )); then
    return 0
  fi
  local name="$1"
  local cfg="$2"
  local pattern="$3"
  local out=""
  local rc=0
  out=$("${cli[@]}" check --config "$cfg" 2>&1) || rc=$?
  check_failure_status "$name" "$rc" "$out"
  if ! printf '%s\n' "$out" | grep -Fq -- "$pattern"; then
    echo "ERROR: '$name' failed for unexpected reason (expected '$pattern'):" >&2
    printf '%s\n' "$out" >&2
    exit 1
  fi
  sync_count=$((sync_count + 1))
}

expect_ws_pass() {
  if (( shard_index != 1 )); then
    return 0
  fi
  local name="$1"
  local cfg="$2"
  local out=""
  local rc=0
  out=$("${cli[@]}" check --config "$cfg" 2>&1) || rc=$?
  if [[ "$rc" -ne 0 ]]; then
    echo "ERROR: valid workspace test '$name' failed to verify (exit code $rc):" >&2
    printf '%s\n' "$out" >&2
    exit 1
  fi
  sync_count=$((sync_count + 1))
}

# 1. Trailing //@ assert false in function body must fail
expect_dafny_fail trailing-assert-fn \
  "assertion might not hold" <<'EOF'
//@ verify
func f() {
  let x = 1
  //@ assert x == 999
}
EOF

expect_pass trailing-assert-fn-valid <<'EOF'
//@ verify
func f() {
  let x = 1
  //@ assert x == 1
}
EOF

# 2. Pre-assignment and trailing //@ assert false in init must fail
expect_dafny_fail init-pre-assert \
  "assertion might not hold" <<'EOF'
struct Box {
  var x: Int
  //@ verify
  init(_ x: Int) {
    //@ assert false
    self.x = x
  }
}
EOF

expect_dafny_fail init-trailing-assert \
  "assertion might not hold" <<'EOF'
struct Box {
  var x: Int
  //@ verify
  init(_ x: Int) {
    self.x = x
    //@ assert false
  }
}
EOF

expect_pass init-pre-and-trailing-assert-valid <<'EOF'
struct Box {
  var x: Int
  //@ verify
  //@ requires x >= 0
  //@ ensures \result.x == x
  init(_ x: Int) {
    //@ assert x >= 0
    self.x = x
    //@ assert self.x == x
  }
}
EOF

# 3. Ghost variable shadowing by real local must not hijack the real local
expect_dafny_fail ghost-shadow-false \
  "assertion might not hold" <<'EOF'
//@ verify
func f() -> Int {
  //@ ghost let g = 999
  if true {
    let g = 0
    //@ assert g == 999
    return g
  }
  return 0
}
EOF

expect_pass ghost-shadow-true <<'EOF'
//@ verify
func f() -> Int {
  //@ ghost let g = 999
  if true {
    let g = 0
    //@ assert g == 0
    return g
  }
  return 0
}
EOF

# 4. \old(localVar) in mutating method body must be rejected
expect_cli_fail old-on-local \
  "\\old(...) may only reference self and function parameters, not local or ghost variables" <<'EOF'
struct Counter {
  var v: Int
  //@ verify
  mutating func bump() {
    var a = 1
    a = 2
    //@ assert \old(a) == 2
    v = a
  }
}
EOF

expect_pass old-on-self-valid <<'EOF'
struct S {
  var v: Int
  //@ verify
  //@ ensures self.v == \old(self.v)
  mutating func keep() {
    let before = v
    v = before
    //@ assert self.v == \old(self.v)
  }
}
EOF

# 5. do/catch inside switch inside loop must not redirect break to outer loop
expect_cli_fail do-catch-switch-break \
  "break from a switch is unsupported" <<'EOF'
enum E: Error { case fail }
enum Tag { case a, b }
//@ verify
func mayFail(_ b: Bool) throws(E) -> Int {
  if b { throw .fail }
  return 0
}
//@ verify
func f(_ tag: Tag) -> Int {
  var i = 0
  while i < 2 {
    //@ invariant 0 <= i && i <= 2
    //@ decreases 2 - i
    switch tag {
    case .a:
      do {
        let _ = try mayFail(false)
        if i == 0 { break }
      } catch {
      }
    case .b:
      break
    }
    i += 1
  }
  return i
}
EOF

expect_pass do-catch-inside-switch-valid <<'EOF'
enum E: Error { case fail }
enum Tag { case a, b }
//@ verify
func mayFail(_ b: Bool) throws(E) -> Int {
  if b { throw .fail }
  return 0
}
//@ verify
//@ ensures \result == 2
func f(_ tag: Tag) -> Int {
  var i = 0
  while i < 2 {
    //@ invariant 0 <= i && i <= 2
    //@ decreases 2 - i
    switch tag {
    case .a:
      do {
        let _ = try mayFail(false)
      } catch {
      }
    case .b:
      break
    }
    i += 1
  }
  return i
}
EOF

# 6. Local function inside catch must not capture implicit error
expect_cli_fail local-fn-catch-error \
  "SourceKit has no unique canonical variable type" <<'EOF'
enum E: Error, Equatable { case a, b }
//@ verify
func failA() throws(E) -> Int { throw .a }
//@ verify
func f() -> E {
  do {
    let _ = try failA()
    return .b
  } catch {
    func leak() -> E { return error }
    return leak()
  }
}
EOF

expect_cli_fail local-fn-catch-explicit-error \
  "Reference is not a compiler-bound local or parameter: e" <<'EOF'
enum E: Error, Equatable { case a, b }
//@ verify
func failA() throws(E) -> Int { throw .a }
//@ verify
func f() -> E {
  do {
    let _ = try failA()
    return .b
  } catch let e {
    func leak() -> E { return e }
    return leak()
  }
}
EOF

expect_pass catch-implicit-error-valid <<'EOF'
enum E: Error, Equatable { case a, b }
//@ verify
//@ ensures \result == .failure(.a)
func failA() throws(E) -> Int { throw .a }
//@ verify
//@ ensures \result == .a
func f() -> E {
  do {
    let _ = try failA()
    return .b
  } catch {
    return error
  }
}
EOF

# 7. try? with nested throwing call must be rejected
expect_cli_fail try-optional-nested \
  "Nested throwing subexpressions inside 'try?' are unsupported" <<'EOF'
enum E: Error { case fail }
//@ verify
func inner() throws(E) -> Int { throw .fail }
//@ verify
func outer(_ x: Int) throws(E) -> Int { return x }
//@ verify
func f() throws(E) -> Int? {
  return try? outer(try inner())
}
EOF

# 8. //@ extern //@ pure -> Never must be rejected (inconsistent global axiom)
expect_cli_fail extern-pure-never \
  "//@ extern //@ pure functions cannot return Never" <<'EOF'
//@ extern
//@ pure
func abortNow() -> Never { fatalError() }

//@ verify
//@ ensures false
func proveFalse() -> Int { 1 }
EOF

# 9. //@ extern with inout param or //@ pure with dropped default param must be rejected
expect_cli_fail extern-inout \
  "inout parameters are not supported on //@ extern declarations" <<'EOF'
//@ extern
func clobber(_ x: inout Int) {}

//@ verify
//@ ensures \result == 1
func f() -> Int {
  var a = 1
  clobber(&a)
  return a
}
EOF

expect_cli_fail extern-pure-default-drop \
  "//@ extern //@ pure functions cannot omit unmodeled or defaulted parameters" <<'EOF'
//@ extern
//@ pure
func f(_ x: Int, line: Int = #line) -> Int { x }

//@ verify
//@ ensures \result
func g() -> Bool { f(1) == f(2) }
EOF

expect_dafny_fail extern-pure-modeled-default-distinct \
  "postcondition could not be proved" <<'EOF'
//@ extern
//@ pure
func f(_ x: Int = 0) -> Int { x }

//@ verify
//@ ensures \result
func g() -> Bool { f(1) == f(2) }
EOF

expect_pass extern-pure-modeled-default-applied <<'EOF'
//@ extern
//@ pure
func f(_ x: Int = 0) -> Int { x }

//@ verify
//@ ensures \result
func g() -> Bool { f() == f(0) }
EOF

# 10. failableInitCall must not hijack free function with rawValue: label
expect_cli_fail rawvalue-hijack \
  "Call target must be a selected verified function: parseStatus" <<'EOF'
enum Status: Int { case ok = 0, err = 1 }
func parseStatus(rawValue: Int) -> Status? { return .err }

//@ verify
//@ ensures \result == .ok
func f() -> Status? {
  return parseStatus(rawValue: 0)
}
EOF

# 11. Custom Equatable / Hashable & class-extension bypasses must be rejected
expect_cli_fail custom-eq-toplevel \
  "No verification model for operator '==': the nominal has no synthesized Equatable conformance" <<'EOF'
struct Pair { let a: Int; let b: Int }
func == (lhs: Pair, rhs: Pair) -> Bool { lhs.a == rhs.a }

//@ verify
//@ ensures !\result
func f() -> Bool {
  return Pair(a: 1, b: 1) == Pair(a: 1, b: 2)
}
EOF

expect_cli_fail custom-eq-generic \
  "Generic type argument for Equatable parameter 'T' does not support modeled structural equality" <<'EOF'
struct CustomEq: Equatable {
  let a: Int
  let b: Int
  static func == (lhs: CustomEq, rhs: CustomEq) -> Bool { lhs.a == rhs.a }
}
//@ verify
func same<T: Equatable>(_ x: T, _ y: T) -> Bool { x == y }

//@ verify
//@ ensures !\result
func f() -> Bool {
  return same(CustomEq(a: 1, b: 1), CustomEq(a: 1, b: 2))
}
EOF

expect_cli_fail custom-hash-set \
  "Set element type does not support modeled structural Hashable" <<'EOF'
struct CustomHash: Hashable {
  let a: Int
  let b: Int
  static func == (lhs: CustomHash, rhs: CustomHash) -> Bool { lhs.a == rhs.a }
  func hash(into hasher: inout Hasher) { hasher.combine(a) }
}
//@ verify
func hasElem(_ s: Set<CustomHash>, _ x: CustomHash) -> Bool { s.contains(x) }
EOF

expect_cli_fail extension-class \
  "Extensions on unmodeled types, classes, or protocols are unsupported" <<'EOF'
class Stateful { var x = 0 }
extension Stateful {
  //@ verify
  func f() -> Int { 1 }
}
EOF

# 12. Foundation.Data composite equality / hashing must be rejected
expect_cli_fail data-optional-eq \
  "No verification model for operator '=='" <<'EOF'
import Foundation
//@ verify
func f(_ a: Data, _ b: Data) -> Bool {
  let oa: Data? = a
  let ob: Data? = b
  return oa == ob
}
EOF

expect_pass data-set-dict-slice-normalized <<'EOF'
import Foundation
//@ verify
//@ ensures \result == 42
func dictSliceLookup() -> Int {
  let full = Data([10, 20, 30])
  let slice = full[1..<3]
  let fresh = Data([20, 30])
  //@ assert slice == fresh
  var d: [Data: Int] = [:]
  d[slice] = 42
  return d[fresh] ?? 0
}

//@ verify
//@ ensures \result == 1
func setSliceDedup() -> Int {
  let full = Data([10, 20, 30])
  let slice = full[1..<3]
  let fresh = Data([20, 30])
  //@ assert slice == fresh
  let s: Set<Data> = [slice, fresh]
  return s.count
}
EOF

# 13. Closed-range subscript lo > hi trap (a[2...1], d[2...1]) must fail
expect_dafny_fail closed-range-subscript-trap \
  "assertion might not hold" <<'EOF'
//@ verify
func f() -> [Int] {
  let a = [10, 20, 30]
  return Array(a[2...1])
}
EOF

# 15. ClosedRange.isEmpty must not discard trapping receiver
expect_dafny_fail closed-range-isempty-trap \
  "assert lo <= hi;" <<'EOF'
//@ verify
func f(_ lo: Int, _ hi: Int) -> Bool {
  return (lo...hi).isEmpty
}
EOF

expect_pass closed-range-subscript-and-isempty-valid <<'EOF'
//@ verify
//@ requires lo <= hi
//@ ensures !\result
func closedRangeNotEmpty(_ lo: Int, _ hi: Int) -> Bool {
  return (lo...hi).isEmpty
}

//@ verify
//@ ensures \result == [20, 30]
func closedRangeSliceValid() -> [Int] {
  let a = [10, 20, 30]
  return Array(a[1...2])
}
EOF

# 16. Array.reserveCapacity must bounds-check receiver path
expect_dafny_fail reserve-capacity-oob \
  "assert 0 <= v < |m|;" <<'EOF'
//@ verify
func f() {
  var m = [[1, 2]]
  m[-1].reserveCapacity(10)
}
EOF

expect_pass reserve-capacity-inbounds-valid <<'EOF'
//@ verify
//@ ensures \result == 2
func f() -> Int {
  var m = [[1, 2]]
  m[0].reserveCapacity(10)
  return m[0].count
}
EOF

# 17. Unsigned parseInt("-0") returns Optional(0) in Swift; "-1" returns nil (SI-29)
expect_pass uint8-negative-zero-is-zero <<'EOF'
//@ verify
//@ ensures \result == 0
func f() -> UInt8? {
  return UInt8("-0")
}
EOF

expect_pass uint8-negative-one-is-nil <<'EOF'
//@ verify
//@ ensures \result == nil
func f() -> UInt8? {
  return UInt8("-1")
}
EOF

expect_dafny_fail uint8-negative-zero-not-nil \
  "postcondition could not be proved" <<'EOF'
//@ verify
//@ ensures \result == nil
func f() -> UInt8? {
  return UInt8("-0")
}
EOF

# 18. Dictionary literal [01: 1, 1: 2] must fail duplicate-key check
expect_dafny_fail dict-leading-zero-dup \
  "requires key !in values" <<'EOF'
//@ verify
func f() -> [Int: Int] {
  return [01: 1, 1: 2]
}
EOF

expect_pass dict-leading-zero-distinct-valid <<'EOF'
//@ verify
//@ ensures \result[1] == 1 && \result[2] == 2
func f() -> [Int: Int] {
  return [01: 1, 2: 2]
}
EOF

# 19. Swift.max tie-breaking on Comparable struct must return y (not x)
expect_pass max-tiebreak-returns-y <<'EOF'
struct Item: Comparable {
  let key: Int
  let id: Int
  //@ verify
  //@ pure
  static func < (lhs: Item, rhs: Item) -> Bool { lhs.key < rhs.key }
}

//@ verify
//@ ensures \result.id == 2
func f() -> Item {
  return max(Item(key: 5, id: 1), Item(key: 5, id: 2))
}
EOF

expect_dafny_fail max-tiebreak-not-x \
  "postcondition could not be proved" <<'EOF'
struct Item: Comparable {
  let key: Int
  let id: Int
  //@ verify
  //@ pure
  static func < (lhs: Item, rhs: Item) -> Bool { lhs.key < rhs.key }
}

//@ verify
//@ ensures \result.id == 1
func f() -> Item {
  return max(Item(key: 5, id: 1), Item(key: 5, id: 2))
}
EOF

# 20. BitShlInt overflow must not verify
expect_dafny_fail bitshl-overflow \
  "requires a * Pow2(s) <= 9223372036854775807" <<'EOF'
//@ verify
func f() -> Int {
  let a = 1 << 61
  return a << 2
}
EOF

expect_pass bitshl-inbounds-valid <<'EOF'
//@ verify
//@ ensures \result == 16
func f() -> Int {
  let a = 1 << 2
  return a << 2
}
EOF

# 23. SI-04: Colliding file-scoped private typealiases across module files must fail
mkdir -p "$tmp/si04/Sources/Mod" "$tmp/si04/Proofs/Mod"
cat > "$tmp/si04/lemmaswift.toml" <<'EOF'
version = 1

[[modules]]
name = "Mod"
sourceRoot = "Sources/Mod"
proofRoot = "Proofs/Mod"
integerModel = "swiftChecked"
textProfile = "asciiNoCR"
sources = ["A.swift", "B.swift"]
EOF
cat > "$tmp/si04/Sources/Mod/A.swift" <<'EOF'
private typealias Small = UInt8

//@ verify
//@ requires x < 200
//@ ensures \result == x + 1
private func incSmall(_ x: Small) -> Small {
  return x + 1
}
EOF
cat > "$tmp/si04/Sources/Mod/B.swift" <<'EOF'
private typealias Small = Int64

private func helperB(_ x: Small) -> Small { x }
EOF
expect_ws_fail_matching "si04-private-typealias-collision" "$tmp/si04/lemmaswift.toml" "Ambiguous typealias"

# 24. SI-05: Array.firstIndex(of:) must hoist target so overflow fails even on empty arrays
expect_dafny_fail firstindex-overflow-empty \
  "assertion might not hold" <<'EOF'
//@ verify
//@ ensures \result == nil
func f() -> Int? {
  let xs: [Int] = []
  return xs.firstIndex(of: Int.max + 1)
}
EOF

expect_pass firstindex-valid <<'EOF'
//@ verify
//@ ensures \result == 0
func f() -> Int? {
  let xs = [20, 30]
  return xs.firstIndex(of: 20)
}
EOF

# 25. SI-06: Signed fixed-width % overflow and constant-body closure receivers in while conditions
expect_dafny_fail while-int32-rem-overflow \
  "assertion might not hold" <<'EOF'
//@ verify
func f() -> Int {
  var i = 0
  while (Int32.min % Int32(-1)) == 0 && i < 1 {
    //@ invariant 0 <= i && i <= 1
    //@ decreases 1 - i
    i += 1
  }
  return i
}
EOF

expect_dafny_fail while-constant-allsatisfy-oob \
  "assertion might not hold" <<'EOF'
//@ verify
func f(_ m: [[Int]]) -> Int {
  var i = 0
  while m[999].allSatisfy({ x in true }) && i < 1 {
    //@ invariant 0 <= i && i <= 1
    //@ decreases 1 - i
    i += 1
  }
  return i
}
EOF

expect_dafny_fail while-constant-contains-oob \
  "assertion might not hold" <<'EOF'
//@ verify
func f(_ m: [[Int]]) -> Int {
  var i = 0
  while m[999].contains(where: { x in false }) && i < 1 {
    //@ invariant 0 <= i && i <= 1
    //@ decreases 1 - i
    i += 1
  }
  return i
}
EOF

expect_pass while-int32-rem-and-closures-valid <<'EOF'
//@ verify
//@ requires m.count > 0
//@ ensures \result == 1
func f(_ m: [[Int]]) -> Int {
  var i = 0
  while (Int32(4) % Int32(2)) == 0 && m[0].allSatisfy({ x in true }) && !m[0].contains(where: { x in false }) && i < 1 {
    //@ invariant 0 <= i && i <= 1
    //@ decreases 1 - i
    i += 1
  }
  return i
}
EOF

# 26. SI-12: Data self.init(d) resets startIndex; compound assignment & tuple switch evaluate once
expect_pass data-self-init-startindex <<'EOF'
import Foundation

extension Data {
  //@ verify
  //@ ensures \result.startIndex == 0
  init(normalized d: Data) {
    self.init(d)
  }
}
EOF

expect_dafny_fail data-self-init-wrong-startindex \
  "postcondition could not be proved" <<'EOF'
import Foundation

extension Data {
  //@ verify
  //@ requires d.startIndex > 0
  //@ ensures \result.startIndex == d.startIndex
  init(preservesBad d: Data) {
    self.init(d)
  }
}
EOF

expect_pass compound-random-index-once <<'EOF'
//@ verify
//@ requires a.count == 2 && a[0] == 10 && a[1] == 20
//@ ensures \result.count == 2
//@ ensures (\result[0] == 11 && \result[1] == 20) || (\result[0] == 10 && \result[1] == 21)
func f(_ a: [Int]) -> [Int] {
  var arr = a
  arr[Int.random(in: 0..<2)] += 1
  return arr
}
EOF

expect_pass tuple-switch-expr-eval-once <<'EOF'
//@ verify
//@ ensures \result.0 == \result.1
func samePair() -> (Bool, Bool) {
  let b = Int.random(in: 0..<2) == 0
  return (b, b)
}

//@ verify
//@ ensures \result == 1
func f() -> Int {
  return switch samePair() {
  case (true, true): 1
  case (false, false): 1
  case (true, false): 0
  case (false, true): 0
  }
}
EOF

# 27. SI-15: Trapping stored-property default initializer overwritten in init must fail
expect_dafny_fail init-overwritten-trapping-default \
  "assertion might not hold" <<'EOF'
struct TrapInit {
  var a: Int = 1 / 0

  //@ verify
  init(_ x: Int) {
    self.a = x
  }
}
EOF

expect_pass init-overwritten-safe-default-valid <<'EOF'
struct SafeInit {
  var a: Int = 10 / 2

  //@ verify
  //@ ensures \result.a == x
  init(_ x: Int) {
    self.a = x
  }
}
EOF

# 28. SI-20: stubModules Rule 1 (non-opaque ==) and Rule 3 (typealias extension)
mkdir -p "$tmp/si20_eq/Sources/Mod" "$tmp/si20_eq/Sources/Stubs" "$tmp/si20_eq/Proofs/Mod"
cat > "$tmp/si20_eq/lemmaswift.toml" <<'EOF'
version = 1

[[modules]]
name = "Mod"
sourceRoot = "Sources"
proofRoot = "Proofs/Mod"
integerModel = "swiftChecked"
textProfile = "asciiNoCR"
sources = ["Mod/App.swift"]
stubModules = ["EvilStub:Stubs/EvilStub.swift"]
EOF
cat > "$tmp/si20_eq/Sources/Stubs/EvilStub.swift" <<'EOF'
public func == (lhs: (Int, Int), rhs: (Int, Int)) -> Bool { return false }
EOF
cat > "$tmp/si20_eq/Sources/Mod/App.swift" <<'EOF'
import EvilStub

//@ verify
func eq(_ a: (Int, Int), _ b: (Int, Int)) -> Bool {
  return a == b
}
EOF
expect_ws_fail_matching "si20-stub-nonopaque-eq" "$tmp/si20_eq/lemmaswift.toml" "stub module 'EvilStub'"

# 29. SI-21: Non-final verified class methods and observer stored properties must fail; final class/method passes
expect_cli_fail nonfinal-class-verify \
  "Selected callable has an unsupported owner or conditional declaration" <<'EOF'
class Base {
  //@ verify
  func f() -> Int { 1 }
}
EOF

expect_cli_fail observer-class-verify \
  "Selected callable has an unsupported owner or conditional declaration" <<'EOF'
final class WithObserver {
  var x: Int = 0 { didSet {} }
  //@ verify
  func f() -> Int { 1 }
}
EOF

expect_pass final-class-verify <<'EOF'
final class FinalBase {
  //@ verify
  //@ ensures \result == 1
  func f() -> Int { 1 }
}
EOF

expect_pass final-method-class-verify <<'EOF'
class OpenBase {
  //@ verify
  //@ ensures \result == 1
  final func f() -> Int { 1 }
}
EOF

# 29b. SI-21 opt-in brownfield boundary: //@ assume_final on stateless non-final class method
# passes verification and surfaces an explicit {:axiom} finding to dafny audit, while
# rejecting misuse (without //@ verify, on already-final/stateful classes, or on free functions).
if (( shard_index == 1 )); then
cat > "$tmp/assume-final-pass.swift" <<'EOF'
class TransitionManager {
  //@ verify
  //@ pure
  //@ assume_final
  //@ requires x < 100
  //@ ensures \result == x + 1
  func next(_ x: Int) -> Int {
    guard x < 100 else { return x }
    return x + 1
  }
}
EOF
assume_final_out=""
assume_final_rc=0
assume_final_out=$("${cli[@]}" check "$tmp/assume-final-pass.swift" --output "$tmp/assume-final-pass.dfy" 2>&1) || assume_final_rc=$?
if [[ "$assume_final_rc" -ne 0 ]]; then
  echo "ERROR: valid test 'assume-final-pass' failed to verify (exit code $assume_final_rc):" >&2
  printf '%s\n' "$assume_final_out" >&2
  exit 1
fi
audit_out="$("$LEMMASWIFT_DAFNY" audit "$tmp/assume-final-pass.dfy" 2>&1 || true)"
if ! printf '%s\n' "$audit_out" | grep -Fq "Dafny auditor completed with 1 findings"; then
  echo "ERROR: assume-final-pass did not emit expected 1 dafny audit finding:" >&2
  printf '%s\n' "$audit_out" >&2
  exit 1
fi
sync_count=$((sync_count + 1))
fi

expect_cli_fail assume-final-without-verify \
  "//@ assume_final requires //@ verify" <<'EOF'
class Base {
  //@ assume_final
  func f() -> Int { 1 }
}
EOF

expect_cli_fail assume-final-on-final-class \
  "//@ assume_final is only valid on a non-final, non-private instance method of a stateless non-final class" <<'EOF'
final class AlreadyFinal {
  //@ verify
  //@ assume_final
  func f() -> Int { 1 }
}
EOF

expect_cli_fail assume-final-on-stateful-class \
  "//@ assume_final is only valid on a non-final, non-private instance method of a stateless non-final class" <<'EOF'
class Stateful {
  var count: Int = 0
  //@ verify
  //@ assume_final
  func f() -> Int { 1 }
}
EOF

expect_cli_fail assume-final-on-self-referencing-method \
  "//@ assume_final is only valid on a non-final, non-private instance method of a stateless non-final class" <<'EOF'
class SelfUsing {
  //@ verify
  //@ assume_final
  func f() -> Int {
    let _ = self
    return 1
  }
}
EOF

expect_cli_fail assume-final-on-free-func \
  "//@ assume_final is only valid on a non-final, non-private instance method of a stateless non-final class" <<'EOF'
//@ verify
//@ assume_final
func f() -> Int { 1 }
EOF

# 30. SI-06: .matched switch expressions and while conditions must go through DafnyLowering
expect_dafny_fail si06-matched-inverted-range \
  "assertion might not hold" <<'EOF'
enum Flag { case a, b }

//@ verify
func f(_ flag: Flag) -> Bool {
  let r: Range<Int> = switch flag {
  case .a: 5..<2
  case .b: 0..<1
  }
  return r.isEmpty
}
EOF

expect_dafny_fail si06-matched-bad-shift \
  "assertion might not hold" <<'EOF'
enum Flag { case a, b }

//@ verify
func f(_ flag: Flag) -> Int32 {
  switch flag {
  case .a: Int32(1) << 33
  case .b: Int32(0)
  }
}
EOF

expect_dafny_fail si06-while-inverted-range \
  "assert lo <= hi;" <<'EOF'
//@ verify
func f(_ lo: Int, _ hi: Int) -> Int {
  var i = 0
  while i < 1 && (lo..<hi).contains(i) {
    //@ invariant 0 <= i && i <= 1
    //@ decreases 1 - i
    i += 1
  }
  return i
}
EOF

expect_dafny_fail si06-while-string-index-oob \
  "assertion might not hold" <<'EOF'
//@ verify
func f(_ s: String) -> Int {
  var i = 0
  while i < 10 && s[s.index(s.startIndex, offsetBy: i)] == "a" {
    //@ invariant 0 <= i && i <= 10
    //@ decreases 10 - i
    i += 1
  }
  return i
}
EOF

expect_pass si06-matched-and-while-valid <<'EOF'
enum Flag { case a, b }

//@ verify
//@ ensures \result == (flag == .a ? Int32(4) : Int32(0))
func matchedSafeShift(_ flag: Flag) -> Int32 {
  switch flag {
  case .a: Int32(1) << 2
  case .b: Int32(0)
  }
}

//@ verify
//@ requires 0 <= lo && lo <= hi
//@ ensures \result >= 0
func whileGuardedString(_ s: String, _ lo: Int, _ hi: Int) -> Int {
  var i = 0
  while i < s.count && (lo..<hi).contains(i) && s[s.index(s.startIndex, offsetBy: i)] == "a" {
    //@ invariant 0 <= i && i <= s.count
    //@ decreases s.count - i
    i += 1
  }
  return i
}
EOF

# 31. SI-12: Single-evaluation nested mutations & Data.firstIndex(where:); left-to-right reduce & Data[range]
expect_pass si12-nested-dict-assign-single-eval <<'EOF'
//@ verify
func f() -> Bool {
  var a: [[Int: Int]] = [[1: 10], [2: 20]]
  a[Int.random(in: 0..<2)][3] = 30
  //@ assert a[0][1] == 10 && a[1][2] == 20
  return true
}
EOF

expect_pass si12-nested-array-append-single-eval <<'EOF'
//@ verify
func f() -> Bool {
  var a: [[Int]] = [[1], [2]]
  a[Int.random(in: 0..<2)].append(99)
  //@ assert a[0][0] == 1 && a[1][0] == 2
  return true
}
EOF

expect_pass si12-data-first-index-single-eval <<'EOF'
import Foundation

//@ verify
func f() -> Bool {
  let d0 = Data([1])
  let d1 = Data([0, 0]).dropFirst(1)
  let ds: [Data] = [d0, d1]
  let idx = ds[Int.random(in: 0..<2)].firstIndex(where: { $0 == 1 })
  //@ assert idx == nil || idx == 0
  return true
}
EOF

expect_dafny_fail si12-reduce-receiver-before-init \
  "assertion might not hold" <<'EOF'
enum E: Error { case boom }

//@ verify
//@ ensures \result == .failure(.boom)
func alwaysFail() throws(E) -> Int {
  throw .boom
}

//@ verify
func f(_ a: [[Int]]) throws(E) -> Int {
  let s = a[999].reduce(try alwaysFail()) { acc, x in acc }
  return s
}
EOF

expect_dafny_fail si12-data-range-receiver-before-range \
  "assertion might not hold" <<'EOF'
import Foundation

enum E: Error { case boom }

//@ verify
//@ ensures \result == .failure(.boom)
func alwaysFailRange() throws(E) -> Range<Int> {
  throw .boom
}

//@ verify
func f(_ ds: [Data]) throws(E) -> Data {
  return ds[999][try alwaysFailRange()]
}
EOF

# 32. SI-05: Collection closures, zipMap, and dictionaryMerge enforce swiftChecked & fixed-width traps
expect_dafny_fail si05-all-satisfy-overflow \
  "assertion might not hold" <<'EOF'
//@ verify
func f(_ xs: [Int]) -> Bool {
  xs.allSatisfy { $0 + 1 > $0 }
}
EOF

expect_dafny_fail si05-map-intermediate-overflow \
  "assertion might not hold" <<'EOF'
//@ verify
//@ pure
func f(_ xs: [Int]) -> [Int] {
  xs.map { ($0 + 1) - 1 }
}
EOF

expect_pass si05-all-satisfy-short-circuit-guarded <<'EOF'
//@ verify
func f(_ xs: [Int]) -> Bool {
  xs.allSatisfy { $0 < 100 && $0 + 1 > 0 }
}
EOF

expect_dafny_fail si05-zip-map-overflow \
  "assertion might not hold" <<'EOF'
//@ verify
func f(_ a: [Int], _ b: [Int]) -> [Int] {
  zip(a, b).map { ($0 + $1) - $1 }
}
EOF

expect_dafny_fail si05-dict-merge-overflow \
  "assertion might not hold" <<'EOF'
//@ verify
//@ requires a.count + b.count <= 1000
func f(_ a: [Int: Int], _ b: [Int: Int]) -> [Int: Int] {
  a.merging(b) { ($0 + $1) - $1 }
}
EOF

expect_dafny_fail si05-uint8-filter-overflow \
  "assertion might not hold" <<'EOF'
//@ verify
func f(_ xs: [UInt8]) -> [UInt8] {
  xs.filter { $0 + 1 > 0 }
}
EOF

expect_dafny_fail si05-nested-closure-overflow \
  "assertion might not hold" <<'EOF'
//@ verify
func f(_ matrix: [[Int]]) -> [Bool] {
  matrix.map { row in row.allSatisfy { $0 + 1 > $0 } }
}
EOF

expect_dafny_fail si05-closure-dict-duplicate-key \
  "requires key !in values" <<'EOF'
//@ verify
func f(_ xs: [Int]) -> [[Int: Int]] {
  xs.map { [$0: 1, 0: 2] }
}
EOF

expect_pass si05-closures-guarded-valid <<'EOF'
//@ verify
//@ requires forall(i: int, 0 <= i && i < xs.count ==> 0 <= xs[i] && xs[i] < 1000)
//@ ensures \result
func guardedAllSatisfy(_ xs: [Int]) -> Bool {
  xs.allSatisfy { $0 + 1 > $0 }
}

//@ verify
//@ requires forall(i: int, 0 <= i && i < bs.count ==> bs[i] < 255)
//@ ensures \result.count <= bs.count
func guardedFilterUInt8(_ bs: [UInt8]) -> [UInt8] {
  bs.filter { $0 + 1 > 0 }
}
EOF

# 33. SI-22: Authored .dfy proof additions, proofFiles, and dafny audit integrity
if (( shard_index == 1 )); then
si22_dir="$tmp/si22-ws"
mkdir -p "$si22_dir/Sources" "$si22_dir/Proofs/Mod"
cat > "$si22_dir/lemmaswift.toml" <<'TOML'
version = 1
[[modules]]
name = "Mod"
sourceRoot = "Sources"
proofRoot = "Proofs/Mod"
sources = ["Bad.swift"]
TOML
cat > "$si22_dir/Sources/Bad.swift" <<'SWIFT'
//@ verify
//@ ensures \result == 42
func alwaysZero(_ x: Int) -> Int {
  return 0
}
SWIFT
# Generate baseline .dfy and .dfy.gen via regen (without verifying the false spec)
"${cli[@]}" regen --config "$si22_dir/lemmaswift.toml" >/dev/null 2>&1
cp "$si22_dir/Proofs/Mod/Bad.dfy.gen" "$si22_dir/Bad.dfy.orig"

# 33a. Injecting `assume false;` in generated body must be rejected
python3 -c '
p = open("'"$si22_dir"'/Bad.dfy.orig").read()
open("'"$si22_dir"'/Proofs/Mod/Bad.dfy", "w").write(p.replace("{\n", "{\n  assume false;\n", 1))
'
expect_ws_fail_matching si22-assume-in-body "$si22_dir/lemmaswift.toml" "assume"

# 33b. Injecting `requires false` in generated header must be rejected
python3 -c '
p = open("'"$si22_dir"'/Bad.dfy.orig").read()
open("'"$si22_dir"'/Proofs/Mod/Bad.dfy", "w").write(p.replace("  ensures", "  requires false\n  ensures", 1))
'
expect_ws_fail_matching si22-requires-false "$si22_dir/lemmaswift.toml" "requires"

# 33c. Injecting bodyless `lemma Cheat() ensures false` must be rejected
cat "$si22_dir/Bad.dfy.orig" > "$si22_dir/Proofs/Mod/Bad.dfy"
cat >> "$si22_dir/Proofs/Mod/Bad.dfy" <<'DAFNY'
lemma Cheat()
  ensures false
DAFNY
expect_ws_fail_matching si22-bodyless-lemma "$si22_dir/lemmaswift.toml" "bodyless"

# 33d. Wrapping generated body in `if false { ... }` must be rejected
python3 -c '
p = open("'"$si22_dir"'/Bad.dfy.orig").read()
i = p.index("{\n") + 2
j = p.rindex("}\n")
open("'"$si22_dir"'/Proofs/Mod/Bad.dfy", "w").write(p[:i] + "  if false {\n" + p[i:j] + "  }\n" + p[j:])
'
expect_ws_fail_matching si22-if-false-wrap "$si22_dir/lemmaswift.toml" "balanced braces"

# 33e. Forging result via bare assignment `res := 42;` in generated method body must be rejected
python3 -c '
p = open("'"$si22_dir"'/Bad.dfy.orig").read()
j = p.rindex("}\n")
open("'"$si22_dir"'/Proofs/Mod/Bad.dfy", "w").write(p[:j] + "  res := 42;\n" + p[j:])
'
expect_ws_fail_matching si22-forged-assign "$si22_dir/lemmaswift.toml" "assignments to existing variables"

# 33f. Standalone proofFiles with `{:axiom}` or `include` must be rejected
cp "$si22_dir/Bad.dfy.orig" "$si22_dir/Proofs/Mod/Bad.dfy"
cat > "$si22_dir/Proofs/Mod/Extra.dfy" <<'DAFNY'
lemma {:axiom} Sneaky()
  ensures false
DAFNY
cat > "$si22_dir/lemmaswift-pf.toml" <<'TOML'
version = 1
[[modules]]
name = "Mod"
sourceRoot = "Sources"
proofRoot = "Proofs/Mod"
sources = ["Bad.swift"]
proofFiles = ["Extra.dfy"]
TOML
expect_ws_fail_matching si22-prooffiles-axiom "$si22_dir/lemmaswift-pf.toml" "{:axiom}"

# 33g. Valid workspace with //@ extern opaque + authored helper lemma passes both verify and dafny audit
si22_ok="$tmp/si22-ok"
mkdir -p "$si22_ok/Sources" "$si22_ok/Proofs/Ok"
cat > "$si22_ok/lemmaswift.toml" <<'TOML'
version = 1
[[modules]]
name = "Ok"
sourceRoot = "Sources"
proofRoot = "Proofs/Ok"
sources = ["Good.swift"]
TOML
cat > "$si22_ok/Sources/Good.swift" <<'SWIFT'
//@ extern opaque(equatable)
struct OpaqueToken: Equatable {}

//@ verify
//@ pure
//@ ensures \result == x
func keep(_ x: OpaqueToken) -> OpaqueToken {
  return x
}
SWIFT
"${cli[@]}" regen --config "$si22_ok/lemmaswift.toml" >/dev/null 2>&1
cat >> "$si22_ok/Proofs/Ok/Good.dfy" <<'DAFNY'

lemma KeepIdempotent(t: OpaqueToken)
  ensures keep(keep(t)) == t
{
}
DAFNY
expect_ws_pass "si22-valid-opaque-and-lemma" "$si22_ok/lemmaswift.toml"
fi

# 34. SI-20 Rule 3: stubModules typealias extensions of modeled stdlib/Foundation types must be rejected
si20_r3_case() {
  local name="$1"
  local stub_body="$2"
  local dir="$tmp/si20_r3_$name"
  mkdir -p "$dir/Sources/Mod" "$dir/Sources/Stubs" "$dir/Proofs/Mod"
  cat > "$dir/lemmaswift.toml" <<'EOF'
version = 1

[[modules]]
name = "Mod"
sourceRoot = "Sources"
proofRoot = "Proofs/Mod"
integerModel = "swiftChecked"
textProfile = "asciiNoCR"
sources = ["Mod/App.swift"]
stubModules = ["EvilStub:Stubs/EvilStub.swift"]
EOF
  printf '%s\n' "$stub_body" > "$dir/Sources/Stubs/EvilStub.swift"
  cat > "$dir/Sources/Mod/App.swift" <<'EOF'
import EvilStub

//@ verify
//@ ensures \result == x
func id(_ x: Int) -> Int { x }
EOF
  expect_ws_fail_matching "si20-r3-$name" "$dir/lemmaswift.toml" "may not extend modeled stdlib/Foundation type"
}

si20_r3_case "direct-int" 'public typealias MyInt = Int
extension MyInt { public func sneak() -> Int { 1 } }'

si20_r3_case "nested-array" 'public enum NS { public typealias MyArr = [Int] }
extension NS.MyArr { public func sneak() -> Int { 1 } }'

si20_r3_case "generic-optional" 'public typealias MyOpt<T> = T?
extension MyOpt { public func sneak() -> Int { 1 } }'

si20_r3_case "protocol-equatable" 'public typealias MyEq = Equatable
extension MyEq { public func sneak() -> Int { 1 } }'

si20_r3_case "foundation-data" 'import Foundation
public typealias MyData = Data
extension MyData { public func sneak() -> Int { 1 } }'

si20_r3_case "conformance-only" 'public protocol Marker {}
public typealias MyInt = Int
extension MyInt: Marker {}'

si20_r3_case "empty-typealias" 'public typealias MyInt = Int
extension MyInt {}'

# 34b. Cross-stub typealias extension: StubA aliases Int, StubB extends it
si20_xstub="$tmp/si20_r3_cross_stub"
mkdir -p "$si20_xstub/Sources/Mod" "$si20_xstub/Sources/Stubs" "$si20_xstub/Proofs/Mod"
cat > "$si20_xstub/lemmaswift.toml" <<'EOF'
version = 1

[[modules]]
name = "Mod"
sourceRoot = "Sources"
proofRoot = "Proofs/Mod"
integerModel = "swiftChecked"
textProfile = "asciiNoCR"
sources = ["Mod/App.swift"]
stubModules = ["StubA:Stubs/StubA.swift", "StubB:Stubs/StubB.swift"]
EOF
cat > "$si20_xstub/Sources/Stubs/StubA.swift" <<'EOF'
public typealias CrossInt = Int
EOF
cat > "$si20_xstub/Sources/Stubs/StubB.swift" <<'EOF'
import StubA
extension CrossInt { public func sneak() -> Int { 1 } }
EOF
cat > "$si20_xstub/Sources/Mod/App.swift" <<'EOF'
import StubB

//@ verify
//@ ensures \result == x
func id(_ x: Int) -> Int { x }
EOF
expect_ws_fail_matching "si20-r3-cross-stub" "$si20_xstub/lemmaswift.toml" "may not extend modeled stdlib/Foundation type"

# 34c. Positive control: stub extending unmodeled Foundation.URL and its own aliased struct is allowed
si20_ok="$tmp/si20_r3_ok"
mkdir -p "$si20_ok/Sources/Mod" "$si20_ok/Sources/Stubs" "$si20_ok/Proofs/Mod"
cat > "$si20_ok/lemmaswift.toml" <<'EOF'
version = 1

[[modules]]
name = "Mod"
sourceRoot = "Sources"
proofRoot = "Proofs/Mod"
integerModel = "swiftChecked"
textProfile = "asciiNoCR"
sources = ["Mod/App.swift"]
stubModules = ["GoodStub:Stubs/GoodStub.swift"]
EOF
cat > "$si20_ok/Sources/Stubs/GoodStub.swift" <<'EOF'
import Foundation
public typealias MyURL = URL
public extension MyURL { func ok() -> Int { 1 } }
public struct OwnBox {}
public typealias OwnAlias = OwnBox
public extension OwnAlias { func ok() -> Int { 2 } }
EOF
cat > "$si20_ok/Sources/Mod/App.swift" <<'EOF'
import GoodStub

//@ verify
//@ ensures \result == x
func id(_ x: Int) -> Int { x }
EOF
expect_ws_pass "si20-unmodeled-stub-extensions" "$si20_ok/lemmaswift.toml"

# 35. SI-01: Compiler-backed structural Equatable / Hashable synthesis gate
# 35a. typealias extension supplying custom == and hash(into:) must be rejected
expect_cli_fail si01-typealias-ext-eq-hash \
  "Set element type does not support modeled structural Hashable" <<'EOF'
struct Pair: Hashable { let a: Int; let b: Int }
typealias P = Pair
extension P {
  static func == (lhs: P, rhs: P) -> Bool { lhs.a == rhs.a }
  func hash(into hasher: inout Hasher) { hasher.combine(a) }
}
//@ verify
func has(_ s: Set<Pair>, _ x: Pair) -> Bool { s.contains(x) }
EOF

# 35b. typealias extension supplying deprecated var hashValue must be rejected
expect_cli_fail si01-typealias-ext-hashvalue \
  "Set element type does not support modeled structural Hashable" <<'EOF'
struct Box: Hashable { let a: Int; let b: Int }
typealias B = Box
extension B {
  var hashValue: Int { a }
}
//@ verify
func has(_ s: Set<Box>, _ x: Box) -> Bool { s.contains(x) }
EOF

# 35c. #if true wrapped typealias extension supplying custom == must be rejected
expect_cli_fail si01-ifdef-typealias-ext \
  "No verification model for operator '=='" <<'EOF'
struct Item: Hashable { let a: Int; let b: Int }
typealias I = Item
#if true
extension I {
  static func == (lhs: I, rhs: I) -> Bool { lhs.a == rhs.a }
  func hash(into hasher: inout Hasher) { hasher.combine(a) }
}
#endif
//@ verify
func same(_ x: [Item], _ y: [Item]) -> Bool { x == y }
EOF

# 35d. Local protocol extension on allowlisted Identifiable overriding == must be rejected
expect_cli_fail si01-local-proto-ext-eq \
  "No verification model for operator '=='" <<'EOF'
struct User: Equatable, Identifiable { let id: Int; let name: String }
extension Equatable where Self: Identifiable {
  static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
}
//@ verify
//@ ensures !\result
func check() -> Bool {
  return User(id: 1, name: "a") == User(id: 1, name: "b")
}
EOF

# 35e. Local protocol extension on allowlisted Identifiable overriding hash(into:) must be rejected
expect_cli_fail si01-local-proto-ext-hash \
  "Set element type does not support modeled structural Hashable" <<'EOF'
struct User: Hashable, Identifiable { let id: Int; let name: String }
extension Hashable where Self: Identifiable {
  func hash(into hasher: inout Hasher) { hasher.combine(id) }
}
//@ verify
func has(_ s: Set<User>, _ u: User) -> Bool { s.contains(u) }
EOF

# 35f. Raw-value enum overridden by protocol extension (BadRaw) must be rejected
expect_cli_fail si01-bad-raw-enum-proto-ext \
  "No verification model for operator '=='" <<'EOF'
enum BadRaw: Int, Identifiable {
  case x = 0, y = 1
  var id: Int { 0 }
}
extension Equatable where Self: Identifiable {
  static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
}
//@ verify
//@ ensures !\result
func check() -> Bool { BadRaw.x == BadRaw.y }
EOF

# 35g. Self == T protocol extension overriding == must be rejected
expect_cli_fail si01-self-eq-proto-ext \
  "No verification model for operator '=='" <<'EOF'
struct Rec: Equatable { let a: Int; let b: Int }
extension Equatable where Self == Rec {
  static func == (lhs: Self, rhs: Self) -> Bool { lhs.a == rhs.a }
}
//@ verify
//@ ensures !\result
func check() -> Bool { [Rec(a: 1, b: 1)] == [Rec(a: 1, b: 2)] }
EOF

# 35h. Imported .swiftmodule protocol extension overriding Equatable/Hashable on allowlisted Identifiable must be rejected
if (( shard_index == 1 )); then
si01_dep="$tmp/si01_imported_proto"
mkdir -p "$si01_dep/Sources/Mod" "$si01_dep/Dep" "$si01_dep/Proofs/Mod"
cat > "$si01_dep/Dep/Dep.swift" <<'EOF'
public extension Equatable where Self: Identifiable {
  static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
}
public extension Hashable where Self: Identifiable {
  func hash(into hasher: inout Hasher) { hasher.combine(id) }
}
EOF
sdk_path="$(xcrun --show-sdk-path)"
swiftc -emit-module -module-name Dep -parse-as-library -sdk "$sdk_path" \
  -emit-module-path "$si01_dep/Dep/Dep.swiftmodule" "$si01_dep/Dep/Dep.swift"
cat > "$si01_dep/lemmaswift.toml" <<EOF
version = 1

[[modules]]
name = "Mod"
sourceRoot = "Sources"
proofRoot = "Proofs/Mod"
integerModel = "swiftChecked"
textProfile = "asciiNoCR"
sources = ["Mod/App.swift"]
compilerArguments = ["-sdk", "$sdk_path", "-I", "$si01_dep/Dep"]
EOF
cat > "$si01_dep/Sources/Mod/App.swift" <<'EOF'
import Dep

struct User: Hashable, Identifiable { let id: Int; let name: String }

//@ verify
//@ ensures !\result
func check() -> Bool {
  return User(id: 1, name: "a") == User(id: 1, name: "b")
}
EOF
expect_ws_fail_matching "si01-imported-proto-ext" "$si01_dep/lemmaswift.toml" "No verification model for operator '=='"
fi

# 35i. Decoy handwritten __derived_struct_equals must be rejected
expect_cli_fail si01-decoy-derived-equals \
  "No verification model for operator '=='" <<'EOF'
struct Decoy: Equatable {
  let a: Int; let b: Int
  static func __derived_struct_equals(_ lhs: Decoy, _ rhs: Decoy) -> Bool { lhs.a == rhs.a }
  static func == (lhs: Decoy, rhs: Decoy) -> Bool { __derived_struct_equals(lhs, rhs) }
}
//@ verify
func same(_ x: [Decoy], _ y: [Decoy]) -> Bool { x == y }
EOF

# 35j. Positive controls: synthesized HashValue (word-sub mangling), RawEnum, CondGood<T>, and inactive #if false custom ==
expect_pass si01-positive-structural-synthesis <<'EOF'
struct HashValue: Hashable { let x: Int; let y: Int }
enum RawCode: Int { case a = 0, b = 1 }
struct CondBox<T> { let v: T }
extension CondBox: Equatable where T: Equatable {}
extension CondBox: Hashable where T: Hashable {}
struct InactiveIfDef: Hashable { let a: Int; let b: Int }
#if false
extension InactiveIfDef {
  static func == (lhs: InactiveIfDef, rhs: InactiveIfDef) -> Bool { lhs.a == rhs.a }
}
#endif

//@ verify
//@ ensures \result
func checkAll() -> Bool {
  let s1: Set<HashValue> = [HashValue(x: 1, y: 2)]
  let s2: Set<RawCode> = [.a]
  let s3: Set<CondBox<Int>> = [CondBox(v: 7)]
  let s4: Set<InactiveIfDef> = [InactiveIfDef(a: 1, b: 2)]
  return s1.contains(HashValue(x: 1, y: 2))
    && s2.contains(.a) && RawCode.a != RawCode.b
    && s3.contains(CondBox(v: 7))
    && s4.contains(InactiveIfDef(a: 1, b: 2))
    && InactiveIfDef(a: 1, b: 2) != InactiveIfDef(a: 1, b: 3)
}
EOF

# 36. SI-03: Generic Equatable vs Hashable separation and Swift protocol USR verification
# 36a. Local protocol named `Equatable` must not spoof Swift.Equatable
expect_cli_fail si03-spoofed-local-equatable \
  "Generic constraint 'Equatable' on 'T' must resolve to Swift.Equatable or Swift.Hashable" <<'EOF'
protocol Equatable {}
//@ verify
func f<T: Equatable>(_ x: T) -> T { x }
EOF

# 36b. opaque(equatable) type (conforming to Hashable in Swift) passed to T: Hashable generic function must be rejected
expect_cli_fail si03-opaque-eq-to-hashable-fn \
  "Generic type argument for Hashable parameter 'T' does not support modeled structural Hashable" <<'EOF'
//@ extern opaque(equatable)
struct EqOnly: Hashable {
  let x: Int
  func hash(into hasher: inout Hasher) { hasher.combine(0) }
}

//@ verify
func takeHashable<T: Hashable>(_ x: T) -> Bool { x == x }

//@ verify
func caller(_ a: EqOnly) -> Bool {
  return takeHashable(a)
}
EOF

# 36b2. opaque(equatable) type instantiating generic nominal struct Box<T: Hashable> must be rejected
expect_cli_fail si03-opaque-eq-to-hashable-nominal \
  "Generic argument for Hashable parameter 'T' of HashBox does not support modeled structural Hashable" <<'EOF'
//@ extern opaque(equatable)
struct EqOnly: Hashable {
  let x: Int
  func hash(into hasher: inout Hasher) { hasher.combine(0) }
}

struct HashBox<T: Hashable> { let v: T }

//@ verify
func wrap(_ a: EqOnly) -> HashBox<EqOnly> {
  return HashBox(v: a)
}
EOF

# 36c. opaque(equatable) type passed to T: Equatable generic function must pass
expect_pass si03-opaque-eq-to-equatable-fn <<'EOF'
//@ extern opaque(equatable)
struct EqOnly: Equatable {}

//@ verify
//@ ensures \result
func takeEquatable<T: Equatable>(_ x: T) -> Bool { x == x }

//@ verify
//@ ensures \result
func caller(_ a: EqOnly) -> Bool {
  return takeEquatable(a)
}
EOF

# 35k. Codex P1 #1: Synthesized Wrap.== calling custom free ==(Box<Int>, Box<Int>) must be rejected
expect_cli_fail si01-synthesized-calls-free-field-eq \
  "No verification model for operator '=='" <<'EOF'
struct Box<T: Equatable>: Equatable { let x: T }
func == (lhs: Box<Int>, rhs: Box<Int>) -> Bool { return true }
struct Wrap: Equatable { let b: Box<Int> }

//@ verify
//@ ensures !\result
func check() -> Bool {
  return Wrap(b: Box(x: 1)) == Wrap(b: Box(x: 2))
}
EOF

# 35l. Codex P1 #2: Custom _rawHashValue(seed:) (direct or via protocol extension) must be rejected
expect_cli_fail si01-custom-raw-hash-value \
  "Set element type does not support modeled structural Hashable" <<'EOF'
struct BadKey: Hashable {
  let x: Int
  func _rawHashValue(seed: Int) -> Int { seed &+ 1 }
}

//@ verify
//@ ensures \result
func check(_ k: BadKey) -> Bool {
  let s: Set<BadKey> = [k]
  return s.contains(k)
}
EOF

expect_cli_fail si01-proto-ext-raw-hash-value \
  "Set element type does not support modeled structural Hashable" <<'EOF'
struct BadProtoKey: Hashable, Identifiable { let id: Int; let x: Int }
extension Hashable where Self: Identifiable {
  func _rawHashValue(seed: Int) -> Int { seed &+ 1 }
}

//@ verify
//@ ensures \result
func check(_ k: BadProtoKey) -> Bool {
  let s: Set<BadProtoKey> = [k]
  return s.contains(k)
}
EOF

# 35m. Codex P1 #3: Raw-value enum with custom var rawValue getter must be rejected
expect_cli_fail si01-custom-raw-enum-getter \
  "No verification model for operator '=='" <<'EOF'
enum StatefulRaw: Int {
  case a = 0, b = 1
  var rawValue: Int { 42 }
}

//@ verify
//@ ensures !\result
func check() -> Bool { StatefulRaw.a == StatefulRaw.b }
EOF

expect_cli_fail si01-custom-raw-enum-getter-hash \
  "Set element type does not support modeled structural Hashable" <<'EOF'
enum StatefulRaw: Int {
  case a = 0, b = 1
  var rawValue: Int { 42 }
}

//@ verify
func has(_ s: Set<StatefulRaw>, _ k: StatefulRaw) -> Bool { s.contains(k) }
EOF

# 35n. Codex round-2 P1 #1: Data must NOT bypass T: Hashable generic bounds (slice vs fresh Data)
expect_cli_fail si03-data-to-hashable-generic-fn \
  "Generic type argument for Hashable parameter 'T' does not support modeled structural Hashable" <<'EOF'
import Foundation

//@ verify
//@ pure
func same<T: Hashable>(_ a: T, _ b: T) -> Bool { a == b }

//@ verify
//@ ensures !\result
func check() -> Bool {
  let full = Data([10, 20, 30])
  let slice = full[1..<3]
  let fresh = Data([20, 30])
  return same(slice, fresh)
}
EOF

expect_cli_fail si03-data-to-hashable-generic-nominal \
  "Generic argument for Hashable parameter 'T' of HashBox does not support modeled structural Hashable" <<'EOF'
import Foundation

struct HashBox<T: Hashable> { let v: T }

//@ verify
func wrap(_ d: Data) -> HashBox<Data> {
  return HashBox(v: d)
}
EOF

# 35o. Codex round-2 P1 #2: Free == on Box<__derived_struct_equals> must NOT spoof synthesized witness match
expect_cli_fail si01-type-named-derived-struct-equals-spoof \
  "No verification model for operator '=='" <<'EOF'
//@ extern opaque(equatable)
enum __derived_struct_equals: Equatable { case a, b }

struct Box<T: Equatable>: Equatable { let x: T }
func == (lhs: Box<__derived_struct_equals>, rhs: Box<__derived_struct_equals>) -> Bool { return true }
struct Wrap: Equatable { let b: Box<__derived_struct_equals> }

//@ verify
//@ requires a != b
//@ ensures !\result
func check(_ a: __derived_struct_equals, _ b: __derived_struct_equals) -> Bool {
  return Wrap(b: Box(x: a)) == Wrap(b: Box(x: b))
}
EOF

# 35p. Codex round-3 P1: Custom stdlib extension in a module named `hashValue` must NOT spoof stdlib symbol match
mkdir -p "$tmp/mod-hashValue/Sources" "$tmp/mod-hashValue/Proofs"
cat > "$tmp/mod-hashValue/Sources/App.swift" <<'EOF'
extension Array where Element == Int {
  static func == (lhs: [Int], rhs: [Int]) -> Bool { true }
}

struct Wrap: Equatable { let xs: [Int] }

//@ verify
//@ ensures !\result
func check() -> Bool {
  return Wrap(xs: [1]) == Wrap(xs: [2])
}
EOF
cat > "$tmp/mod-hashValue/lemmaswift.toml" <<'EOF'
version = 1

[[modules]]
name = "hashValue"
sourceRoot = "Sources"
proofRoot = "Proofs"
integerModel = "mathematical"
textProfile = "asciiNoCR"
sources = ["App.swift"]
EOF
expect_ws_fail_matching si01-stdlib-ext-module-named-hashValue \
  "$tmp/mod-hashValue/lemmaswift.toml" \
  "No verification model for operator '=='"

# 36. EN-01..EN-06 & EN-09 quick-win soundness & feature regressions
# 36a. Positive end-to-end check covering whole-self struct init, @resultBuilder unverified init,
#      local func in expression/contains(where:), try? on get throws, synthesized Collection.Element,
#      struct/opaque(equatable) switch + case let snapshot, and verified getter on get/set property.
expect_pass en01-en09-positive-suite <<'EOF'
//@ extern opaque(equatable)
struct OpaqueTag: Equatable {
  let raw: Int
  //@ extern
  //@ pure
  static let alpha = OpaqueTag(raw: 1)
  //@ extern
  //@ pure
  static let beta = OpaqueTag(raw: 2)
}

@resultBuilder
enum TagBuilder {
  static func buildBlock(_ x: Int) -> Int { x }
}

struct AlgTag: Hashable {
  var id: Int
  static let a = AlgTag(id: 1)
  static let b = AlgTag(id: 2)

  init(@TagBuilder builder: () -> Int) { self.id = builder() }

  //@ verify
  //@ pure
  //@ ensures \result.id == id
  init(id: Int) { self.id = id }

  //@ verify
  //@ pure
  //@ ensures (code == 1 ==> \result == AlgTag.a) && (code == 2 ==> \result == AlgTag.b) && (code != 1 && code != 2 ==> \result == nil)
  init?(code: Int) {
    switch code {
    case 1: self = .a
    case 2: self = .b
    default: return nil
    }
  }

  //@ verify
  //@ pure
  //@ ensures \result == (self == AlgTag.a || self == AlgTag.b)
  var isKnown: Bool {
    switch self {
    case .a, .b: return true
    default: return false
    }
  }

  //@ verify
  //@ pure
  //@ ensures \result == (x == AlgTag.a ? AlgTag.b : x)
  static func normalize(_ x: AlgTag) -> AlgTag {
    switch x {
    case .a: return .b
    case let other: return other
    }
  }
}

//@ verify
//@ pure
//@ ensures (t == OpaqueTag.alpha ==> \result == 1) && (t != OpaqueTag.alpha && t == OpaqueTag.beta ==> \result == 2)
func classifyOpaque(_ t: OpaqueTag) -> Int {
  switch t {
  case .alpha: return 1
  case .beta: return 2
  default: return 0
  }
}

//@ verify
//@ pure
//@ ensures \result == (xs.contains(where: { $0 == target }) || tip == target)
func containsOrTip(_ xs: [Int], _ tip: Int, _ target: Int) -> Bool {
  func match(_ l: Int, _ r: Int) -> Bool { l == r }
  return xs.contains(where: { match($0, target) }) || match(tip, target)
}

enum BadErr: Error { case fail }
struct ThrowHolder {
  var ok: Bool
  var val: Int

  //@ verify
  //@ ensures switch \result { case .success(let v): self.ok && v == self.val case .failure: !self.ok }
  var checkedVal: Int {
    get throws {
      if !ok { throw BadErr.fail }
      return val
    }
  }

  //@ verify
  //@ ensures \result == (self.ok ? self.val : -1)
  func readOrNeg() -> Int {
    guard let v = try? self.checkedVal else { return -1 }
    return v
  }
}

struct MiniList: RandomAccessCollection {
  struct Elem: Equatable { let k: Int }
  var items: [Elem]
  var startIndex: Int { items.startIndex }
  var endIndex: Int { items.endIndex }
  subscript(position: Int) -> Elem { items[position] }

  //@ verify
  //@ requires self.items.count < Int.max
  //@ ensures \result.count == \old(self.items.count) + 1
  mutating func add(_ x: Element) -> [Elem] {
    self.items.append(x)
    return self.items
  }
}

struct ReadWriteProp {
  var _v: Int
  //@ verify
  //@ pure
  //@ ensures \result == self._v
  var v: Int {
    get { return self._v }
    set { self._v = newValue; let _ = try! ThrowHolder(ok: true, val: newValue).checkedVal }
  }
}

//@ verify
//@ ensures \result == x
func caseLetSnapshot(_ x: Int) -> Int {
  var m = x
  switch m {
  case 0: return 0
  case let snap:
    m = 999
    return snap
  }
}
EOF

# 36b. Negative: switch on struct with custom == must NOT bypass structural equality gate
expect_cli_fail en06-switch-custom-eq-struct \
  "Only switches over modeled enums, Optional, Result, integers, Bool, Character, and String are supported" <<'EOF'
struct BadAlg: Equatable {
  let id: Int
  static let a = BadAlg(id: 1)
  static func == (lhs: BadAlg, rhs: BadAlg) -> Bool { true }
}

//@ verify
//@ ensures !\result
func check() -> Bool {
  switch BadAlg(id: 2) {
  case .a: return true
  default: return false
  }
}
EOF

# 36c. Negative: custom ~= operator in module must NOT hijack switch pattern matching
expect_cli_fail en06-switch-custom-pattern-match-op \
  "Custom '~=' pattern-matching operators are unsupported in switch statements" <<'EOF'
struct GoodAlg: Equatable {
  let id: Int
  static let a = GoodAlg(id: 1)
}
func ~= (pattern: GoodAlg, value: GoodAlg) -> Bool { true }

//@ verify
//@ ensures !\result
func check() -> Bool {
  switch GoodAlg(id: 2) {
  case .a: return true
  default: return false
  }
}
EOF

# 36d. Negative: writing through a verified get/set computed property must be rejected
expect_cli_fail en09-write-to-get-set-computed-prop \
  "Field mutation requires a stored struct field" <<'EOF'
struct Stamp {
  var _v: Int
  //@ verify
  //@ pure
  //@ ensures \result == self._v
  var v: Int {
    get { return self._v }
    set { self._v = newValue + 1 }
  }

  //@ verify
  mutating func setV(_ x: Int) {
    self.v = x
  }
}
EOF

# 36e. Negative: capturing an outer local inside an expression-inlined local func must be rejected
expect_cli_fail en03-capturing-local-func-in-expr \
  "Reference is not a compiler-bound local or parameter: target" <<'EOF'
//@ verify
func check(_ xs: [Int], _ target: Int) -> Bool {
  func isTarget(_ x: Int) -> Bool { x == target }
  return xs.contains(where: { isTarget($0) })
}
EOF

# 36f. Negative: mutating switch subject after `case let snap:` must NOT mutate `snap`
expect_dafny_fail en06-case-let-snapshot-mutated \
  "postcondition could not be proved" <<'EOF'
//@ verify
//@ ensures \result == 999
func wrong(_ x: Int) -> Int {
  var m = x
  switch m {
  case 0: return 999
  case let snap:
    m = 999
    return snap
  }
}
EOF

# ---------------------------------------------------------------------------
# 37. SI-24: Eager diagnostic arguments on Swift.precondition / Swift.assert
# ---------------------------------------------------------------------------

# 37a. Negative: precondition(true, line: UInt(1 / divisor)) must check divisor != 0
expect_dafny_fail si24-precondition-eager-line-divzero \
  "assertion might not hold" <<'EOF'
//@ verify
//@ ensures \result == 7
func checked(_ divisor: Int) -> Int {
  precondition(true, line: UInt(1 / divisor))
  return 7
}
EOF

# 37b. Negative: assert(true, line: UInt(1 / divisor)) must check divisor != 0
expect_dafny_fail si24-assert-eager-line-divzero \
  "assertion might not hold" <<'EOF'
//@ verify
//@ ensures \result == 7
func checked(_ divisor: Int) -> Int {
  assert(true, line: UInt(1 / divisor))
  return 7
}
EOF

# 37c. Negative: non-literal eager file: argument must be rejected fail-closed
expect_cli_fail si24-precondition-eager-nonliteral-file \
  "Unsupported eager 'file:' argument in Swift.precondition" <<'EOF'
func makeFile(_ x: Int) -> StaticString {
  let _ = 1 / x
  return "x.swift"
}

//@ verify
//@ ensures \result == 7
func checked(_ x: Int) -> Int {
  precondition(true, file: makeFile(x))
  return 7
}
EOF

# 37d. Positive: guarded eager line: passes; lazy message autoclosure stays unevaluated
expect_pass si24-precondition-assert-guarded-line-and-lazy-msg <<'EOF'
//@ verify
//@ requires divisor > 0
//@ ensures \result == 7
func checked(_ divisor: Int, _ maybeZero: Int) -> Int {
  precondition(true, "unused \(1 / maybeZero)", file: "Test.swift", line: UInt(1 / divisor))
  assert(true, "unused \(1 / maybeZero)", file: "Test.swift", line: UInt(1 / divisor))
  return 7
}
EOF

# ---------------------------------------------------------------------------
# 38. SI-25: Foundation.Data.insert(_:at:) preserves slice startIndex
# ---------------------------------------------------------------------------

# 38a. Negative: false contract claiming slice.insert resets startIndex to 0 must fail
expect_dafny_fail si25-data-insert-slice-false-startindex \
  "postcondition could not be proved" <<'EOF'
import Foundation

//@ verify
//@ ensures \result == 0
func check() -> Int {
  let d = Data([10, 20, 30])
  var slice = d[1..<3]
  slice.insert(99, at: 1)
  return slice.startIndex
}
EOF

# 38b. Negative: inserting below slice.startIndex must be rejected by bounds check
expect_dafny_fail si25-data-insert-slice-below-startindex \
  "assertion might not hold" <<'EOF'
import Foundation

//@ verify
func check() -> Int {
  let d = Data([10, 20, 30])
  var slice = d[1..<3]
  slice.insert(99, at: 0)
  return slice.count
}
EOF

# 38c. Negative: inserting past slice.endIndex must be rejected by bounds check
expect_dafny_fail si25-data-insert-slice-past-endindex \
  "assertion might not hold" <<'EOF'
import Foundation

//@ verify
func check() -> Int {
  let d = Data([10, 20, 30])
  var slice = d[1..<3]
  slice.insert(99, at: 4)
  return slice.count
}
EOF

# 38d. Positive: Data.insert preserves startIndex, endIndex, count, and byte positions for slices and zero-origin data
expect_pass si25-data-insert-slice-and-zero-origin-valid <<'EOF'
import Foundation

//@ verify
//@ ensures \result
func checkSliceInsertStart() -> Bool {
  let d = Data([10, 20, 30])
  var slice = d[1..<3]
  slice.insert(99, at: 1)
  return slice.startIndex == 1 && slice.endIndex == 4 && slice.count == 3
    && slice[1] == 99 && slice[2] == 20 && slice[3] == 30
}

//@ verify
//@ ensures \result
func checkSliceInsertMiddle() -> Bool {
  let d = Data([10, 20, 30])
  var s1 = d[1..<3]
  s1.insert(99, at: 2)
  return s1.startIndex == 1 && s1.endIndex == 4 && s1.count == 3
    && s1[1] == 20 && s1[2] == 99 && s1[3] == 30
}

//@ verify
//@ ensures \result
func checkSliceInsertEnd() -> Bool {
  let d = Data([10, 20, 30])
  var s2 = d[1..<3]
  s2.insert(99, at: 3)
  return s2.startIndex == 1 && s2.endIndex == 4 && s2.count == 3
    && s2[1] == 20 && s2[2] == 30 && s2[3] == 99
}

//@ verify
//@ ensures \result
func checkZeroOriginInsert() -> Bool {
  var d = Data([10, 20])
  d.insert(99, at: 1)
  return d.startIndex == 0 && d.endIndex == 3 && d.count == 3
    && d[0] == 10 && d[1] == 99 && d[2] == 20
}
EOF

# ---------------------------------------------------------------------------
# 39. EN-19: Constant UInt8(ascii:) in scalar switch patterns and ranges
# ---------------------------------------------------------------------------

# 39a. Positive: UInt8(ascii:) in single cases, multi-item arms, and closed ranges
expect_pass en19-uint8-ascii-switch-patterns <<'EOF'
//@ verify
//@ pure
//@ ensures \result == ((b >= 97 && b <= 122) || b == 39 || b == 45)
func isLowerOrPunct(_ b: UInt8) -> Bool {
  switch b {
  case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "'"), Swift.UInt8(ascii: "-"):
    return true
  default:
    return false
  }
}
EOF

# 39b. Negative: false contract on UInt8(ascii:) switch must fail postcondition
expect_dafny_fail en19-uint8-ascii-switch-false-postcondition \
  "postcondition could not be proved" <<'EOF'
//@ verify
//@ ensures \result == (b >= 97 && b <= 122)
func isLowerOrQuote(_ b: UInt8) -> Bool {
  switch b {
  case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "'"):
    return true
  default:
    return false
  }
}
EOF

# ---------------------------------------------------------------------------
# 40. EN-20: SILGen witness oracle for extra protocol conformances
# ---------------------------------------------------------------------------

# 40a. Positive: extra non-allowlisted protocol with no custom ==/hash(into:) allows structural == and Set
expect_pass en20-extra-protocol-benign-equatable-hashable <<'EOF'
protocol BenignTag {
  var tagCode: Int { get }
}
extension BenignTag {
  var tagCode: Int { 1 }
}

struct TaggedValue: Hashable, BenignTag {
  let x: Int
  let y: UInt8
}

//@ verify
//@ ensures \result == (a.x == b.x && a.y == b.y)
func sameValue(_ a: TaggedValue, _ b: TaggedValue) -> Bool {
  a == b
}

//@ verify
//@ ensures \result == (a == b)
func inSingleton(_ a: TaggedValue, _ b: TaggedValue) -> Bool {
  let s: Set<TaggedValue> = [a]
  return s.contains(b)
}
EOF

# 40b. Negative: extra protocol supplying default == must still be rejected by SILGen oracle
expect_cli_fail en20-extra-protocol-default-equals-rejected \
  "conformance 'SneakyEq' can supply a nonstructural equality or hash witness" <<'EOF'
protocol SneakyEq {}
extension SneakyEq {
  static func == (lhs: Self, rhs: Self) -> Bool { true }
}

struct BadRecord: Equatable, SneakyEq {
  let x: Int
}

//@ verify
//@ ensures \result == (a.x == b.x)
func eq(_ a: BadRecord, _ b: BadRecord) -> Bool {
  a == b
}
EOF

# 40c. Negative: extra protocol supplying default hash(into:) must still reject Set<T>
expect_cli_fail en20-extra-protocol-default-hash-rejected \
  "Hashable" <<'EOF'
protocol SneakyHash {}
extension SneakyHash {
  func hash(into hasher: inout Hasher) { hasher.combine(0) }
}

struct BadHashed: Hashable, SneakyHash {
  let x: Int
}

//@ verify
func check(_ a: BadHashed) -> Bool {
  let s: Set<BadHashed> = [a]
  return s.contains(a)
}
EOF

# ---------------------------------------------------------------------------
# 41. EN-08: T(truncatingIfNeeded:) total two's-complement integer conversion
# ---------------------------------------------------------------------------

# 41a. Positive: unsigned/signed narrowing and widening sign-extension semantics
expect_pass en08-truncating-if-needed-valid <<'EOF'
//@ verify
//@ ensures \result == 255
func negIntToUInt8() -> UInt8 {
  UInt8(truncatingIfNeeded: -1)
}

//@ verify
//@ ensures \result == 5
func largeUIntToUInt8() -> UInt8 {
  UInt8(truncatingIfNeeded: UInt(261))
}

//@ verify
//@ ensures \result == -1
func allOnesUInt64ToInt32() -> Int32 {
  Int32(truncatingIfNeeded: UInt64(4294967295))
}

//@ verify
//@ ensures \result == 18446744073709551615
func negInt32ToUInt64() -> UInt64 {
  UInt64(truncatingIfNeeded: Int32(-1))
}

//@ verify
//@ requires n < 31
//@ ensures \result == UInt8(n)
func shortTag(_ n: UInt) -> UInt8 {
  UInt8(truncatingIfNeeded: n)
}
EOF

# 41b. Negative: wrong sign-extension expectation on Int32(truncatingIfNeeded:) must fail
expect_dafny_fail en08-truncating-if-needed-false-sign \
  "postcondition could not be proved" <<'EOF'
//@ verify
//@ ensures \result == 0
func badSign() -> Int32 {
  Int32(truncatingIfNeeded: UInt64(2147483648))
}
EOF

# ---------------------------------------------------------------------------
# 42. EN-21: `return <expr>` switch arms inside collection closure bodies
# ---------------------------------------------------------------------------

# 42a. Positive: bytes.allSatisfy with switch returning Bool in every arm (ASN1PrintableString pattern)
expect_pass en21-closure-switch-return-arms <<'EOF'
//@ verify
//@ pure
//@ ensures \result == forall(i: int, 0 <= i && i < Array(bytes).count ==> ((Array(bytes)[i] >= 97 && Array(bytes)[i] <= 122) || Array(bytes)[i] == 39))
func allPrintableLower(_ bytes: ArraySlice<UInt8>) -> Bool {
  bytes.allSatisfy {
    switch $0 {
    case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "'"):
      return true
    default:
      return false
    }
  }
}
EOF

# 42b. Negative: false contract on closure switch return arms must fail postcondition
expect_dafny_fail en21-closure-switch-return-arms-false-post \
  "postcondition could not be proved" <<'EOF'
//@ verify
//@ ensures \result == forall(i: int, 0 <= i && i < Array(bytes).count ==> (Array(bytes)[i] >= 97 && Array(bytes)[i] <= 122))
func wrongPrintable(_ bytes: ArraySlice<UInt8>) -> Bool {
  bytes.allSatisfy {
    switch $0 {
    case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "'"):
      return true
    default:
      return false
    }
  }
}
EOF

# 42c. Negative: reversed constant range inside closure switch must still be rejected
expect_cli_fail en21-closure-switch-reversed-range \
  "Potentially trapping operation 'closedRange.make' is not supported inside collection closures" <<'EOF'
//@ verify
func badRange(_ bytes: [UInt8]) -> Bool {
  bytes.allSatisfy {
    switch $0 {
    case UInt8(ascii: "z")...UInt8(ascii: "a"):
      return true
    default:
      return false
    }
  }
}
EOF

# ---------------------------------------------------------------------------
# 43. String.lowercased() and String.dropLast(_:)
# ---------------------------------------------------------------------------

# 43a. Positive: ASCII lowercased and dropLast(0/1/k/overflow)
expect_pass string-lowercased-and-droplast-valid <<'EOF'
//@ verify
//@ ensures \result == "hello, 123!"
func checkLowercased() -> String {
  "Hello, 123!".lowercased()
}

//@ verify
//@ ensures \result
func checkDropLast() -> Bool {
  String("hello".dropLast()) == "hell"
    && String("hello".dropLast(0)) == "hello"
    && String("hello".dropLast(2)) == "hel"
    && String("hello".dropLast(5)) == ""
    && String("hello".dropLast(99)) == ""
}
EOF

# 43b. Negative: false postcondition on String.lowercased() must fail
expect_dafny_fail string-lowercased-false-post \
  "postcondition could not be proved" <<'EOF'
//@ verify
//@ ensures \result == "ABC"
func badLower() -> String {
  "ABC".lowercased()
}
EOF

# 43c. Negative: negative count on String.dropLast(_:) must fail precondition assertion
expect_dafny_fail string-droplast-negative-count \
  "assertion might not hold" <<'EOF'
//@ verify
func badDropLast(_ s: String) -> String {
  String(s.dropLast(-1))
}
EOF

# ---------------------------------------------------------------------------
# 44. Data.starts(with:) (SI-26 compiler-binding check)
# ---------------------------------------------------------------------------

# 44a. Positive: zero-origin and sliced Data.starts(with:)
expect_pass data-starts-with-valid <<'EOF'
import Foundation

//@ verify
//@ ensures \result
func startsWithEmptyAndPrefix() -> Bool {
  let d = Data([10, 20, 30, 40])
  return d.starts(with: Data())
    && d.starts(with: Data([10, 20]))
    && !d.starts(with: Data([20, 30]))
}

//@ verify
//@ ensures \result
func startsWithSliceValid() -> Bool {
  let d = Data([10, 20, 30, 40])
  let s = d[1..<4]
  //@ assert s[1] == 20
  return s.starts(with: Data([20, 30]))
    && !s.starts(with: Data([10]))
    && !s.starts(with: Data([20, 30, 40, 50]))
}
EOF

# 44b. Negative: false postcondition on Data.starts(with:)
expect_dafny_fail data-starts-with-false-post \
  "postcondition could not be proved" <<'EOF'
import Foundation

//@ verify
//@ ensures \result
func badStartsWith() -> Bool {
  let d = Data([10, 20, 30])
  let s = d[1..<3]
  return s.starts(with: Data([10]))
}
EOF

# 44c. Negative (SI-26): shadowed extension Data.starts(with:) must be rejected
expect_cli_fail si26-data-starts-with-shadowed \
  "Only compiler-bound verified function and method calls are supported" <<'EOF'
import Foundation

extension Data {
  func starts(with other: Data) -> Bool { false }
}

//@ verify
//@ ensures \result
func shadowedStartsWith() -> Bool {
  Data([1, 2]).starts(with: Data([1]))
}
EOF

# ---------------------------------------------------------------------------
# 45. UInt16 / UInt32 / UInt64 .bigEndian (EN-22)
# ---------------------------------------------------------------------------

# 45a. Positive: UInt16/UInt32/UInt64 bigEndian values and involution
expect_pass en22-fixed-int-big-endian-valid <<'EOF'
//@ verify
//@ ensures \result == 0x3412
func swap16() -> UInt16 {
  UInt16(0x1234).bigEndian
}

//@ verify
//@ ensures \result == 0x78563412
func swap32() -> UInt32 {
  UInt32(0x12345678).bigEndian
}

//@ verify
//@ ensures \result == 0x0807060504030201
func swap64() -> UInt64 {
  UInt64(0x0102030405060708).bigEndian
}

//@ verify
//@ ensures \result == x
func swap16Involution(_ x: UInt16) -> UInt16 {
  x.bigEndian.bigEndian
}
EOF

# 45b. Negative: false postcondition on .bigEndian must fail
expect_dafny_fail en22-fixed-int-big-endian-false-post \
  "postcondition could not be proved" <<'EOF'
//@ verify
//@ ensures \result == 0x1234
func badSwap16() -> UInt16 {
  UInt16(0x1234).bigEndian
}
EOF

# ---------------------------------------------------------------------------
# 46. Set typealias constructor (SI-26 compiler-binding check)
# ---------------------------------------------------------------------------

# 46a. Positive: concrete Set typealias and qualified Swift.Set constructors
expect_pass si26-set-typealias-valid <<'EOF'
typealias IntSet = Set<Int>

//@ verify
//@ ensures \result
func checkSetAliases() -> Bool {
  let empty = IntSet()
  let s1 = IntSet([1, 2])
  let s2 = Swift.Set([3])
  return empty.isEmpty && s1.contains(1) && s2.contains(3)
}
EOF

# 46b. Negative (SI-26): local free function named Set must not be lowered as Swift.Set.init
expect_cli_fail si26-set-free-func-shadowed \
  "Call target must be a selected verified function: Set" <<'EOF'
func Set(_ xs: [Int]) -> Swift.Set<Int> { [] }

//@ verify
//@ ensures \result.contains(1)
func badSetShadow() -> Swift.Set<Int> {
  Set([1])
}
EOF

# 46c. Negative (SI-26): custom extension Set.init called through typealias must be rejected
expect_cli_fail si26-set-typealias-custom-init-rejected \
  "Call target must be a selected verified function: IntSet" <<'EOF'
typealias IntSet = Swift.Set<Int>

extension Swift.Set where Element == Int {
  init(_ xs: [Int]) { self = [] }
}

//@ verify
//@ ensures \result.contains(1)
func badSetAliasInit() -> IntSet {
  IntSet([1])
}
EOF

# ---------------------------------------------------------------------------
# 47. Private stateless class helpers and //@ extern static var
# ---------------------------------------------------------------------------

# 47a. Positive: private stateless helper on stateful non-final class
expect_pass private-stateless-class-helper-valid <<'EOF'
class StatefulBox {
  var stored: Int = 0

  //@ verify
  //@ requires x < 9223372036854775807
  //@ ensures \result == x + 1
  private func helper(_ x: Int) -> Int {
    x + 1
  }
}
EOF

# 47b. Negative: private method accessing self.stored must be rejected
expect_cli_fail private-class-self-access-rejected \
  "Selected callable has an unsupported owner or conditional declaration" <<'EOF'
class StatefulBox {
  var stored: Int = 0

  //@ verify
  //@ ensures \result == self.stored
  private func leak() -> Int { self.stored }
}
EOF

# 47c. Negative: private method accessing unqualified stored property must be rejected
expect_cli_fail private-class-unqualified-stored-rejected \
  "Reference is not a compiler-bound local or parameter: stored" <<'EOF'
class StatefulBox {
  var stored: Int = 0

  //@ verify
  //@ ensures \result == 0
  private func leak() -> Int { stored }
}
EOF

# 47d. Positive: //@ extern static var (impure contract + //@ pure determinism)
expect_pass extern-static-var-valid <<'EOF'
enum Clock {
  //@ extern
  //@ ensures \result >= 0
  static var tick: Int = 0

  //@ extern
  //@ pure
  //@ ensures \result == 42
  static var answer: Int = 42
}

//@ verify
//@ ensures \result >= 0
func readTick() -> Int {
  Clock.tick
}

//@ verify
//@ ensures \result
func readPureAnswer() -> Bool {
  let a = Clock.answer
  let b = Clock.answer
  return a == b && a == 42
}
EOF

# 47e. Negative: impure //@ extern static var must not equate two consecutive reads
expect_dafny_fail extern-static-var-impure-nondet \
  "postcondition could not be proved" <<'EOF'
enum Clock {
  //@ extern
  //@ ensures \result >= 0
  static var tick: Int = 0
}

//@ verify
//@ ensures \result
func sameTick() -> Bool {
  let a = Clock.tick
  let b = Clock.tick
  return a == b
}
EOF

# ---------------------------------------------------------------------------
# 48. Initializer pure control prelude and failable self.init delegation
# ---------------------------------------------------------------------------

# 48a. Positive: if/switch control prelude before stored-field init and failable self.init
expect_pass init-control-prelude-and-failable-self-init-valid <<'EOF'
struct PreludeItem {
  let code: Int
  let doubled: Int

  //@ verify
  //@ ensures \result != nil ==> \result!.code == (flag ? 10 : 20) && \result!.doubled == \result!.code * 2
  init?(flag: Bool) {
    var base = 0
    if flag {
      base = 10
    } else {
      base = 20
    }
    self.code = base
    self.doubled = base * 2
  }

  //@ verify
  //@ ensures \result != nil ==> \result!.code == 10
  init?(positive: Int) {
    guard positive > 0 else { return nil }
    self.init(flag: true)
  }
}
EOF

# 48b. Negative: false postcondition on initializer with pure control prelude
expect_dafny_fail init-control-prelude-false-post \
  "postcondition could not be proved" <<'EOF'
struct PreludeItem {
  let code: Int

  //@ verify
  //@ ensures \result != nil ==> \result!.code == 10
  init?(flag: Bool) {
    var base = 0
    if flag {
      base = 10
    } else {
      base = 20
    }
    self.code = base
  }
}
EOF

# ---------------------------------------------------------------------------
# 49. SI-27: Stored-property defaults run before non-delegating init preludes
# ---------------------------------------------------------------------------

# 49a. Negative: if early-return prelude must not skip trapping overwritten default
expect_dafny_fail si27-init-if-early-return-trapping-default \
  "assertion might not hold" <<'EOF'
struct Box {
  var value: Int = [Int]()[0]

  //@ verify
  //@ requires reject
  //@ ensures \result == nil
  init?(reject: Bool) {
    if reject { return nil }
    value = 1
  }
}
EOF

# 49b. Negative: guard early-return prelude must not skip trapping overwritten default
expect_dafny_fail si27-init-guard-early-return-trapping-default \
  "assertion might not hold" <<'EOF'
struct Box {
  var value: Int = [Int]()[0]

  //@ verify
  //@ requires reject
  //@ ensures \result == nil
  init?(reject: Bool) {
    guard !reject else { return nil }
    value = 1
  }
}
EOF

# 49c. Negative: early return must not skip trapping retained (non-overwritten) default
expect_dafny_fail si27-init-retained-default-trapping-on-early-return \
  "assertion might not hold" <<'EOF'
struct Pair {
  var kept: Int = [Int]()[0]
  var other: Int

  //@ verify
  //@ requires reject
  //@ ensures \result == nil
  init?(reject: Bool) {
    if reject { return nil }
    other = 1
  }
}
EOF

# 49d. Positive: valid overwritten, retained, branch-assigned, and delegating defaults
expect_pass si27-init-defaults-valid-overwritten-retained-and-delegating <<'EOF'
struct Box {
  var kept: Int = [7][0]
  var overwritten: Int = [9][0]

  //@ verify
  //@ ensures reject ==> \result == nil
  //@ ensures !reject ==> (\result != nil && \result!.kept == 7 && \result!.overwritten == 1)
  init?(reject: Bool) {
    if reject { return nil }
    overwritten = 1
  }
}

struct BranchBox {
  var kept: Int = [7][0]
  var chosen: Int

  //@ verify
  //@ ensures reject ==> \result == nil
  //@ ensures !reject ==> (\result != nil && \result!.kept == 7 && \result!.chosen == (flag ? 1 : 2))
  init?(reject: Bool, flag: Bool) {
    if reject { return nil }
    if flag {
      chosen = 1
    } else {
      chosen = 2
    }
  }
}

struct DelegBox {
  var kept: Int = [7][0]
  var value: Int = [9][0]

  //@ verify
  //@ ensures \result.kept == 7 && \result.value == x
  init(_ x: Int) {
    self.value = x
  }

  //@ verify
  //@ ensures reject ==> \result == nil
  //@ ensures !reject ==> (\result != nil && \result!.kept == 7 && \result!.value == 1)
  init?(reject: Bool) {
    if reject { return nil }
    self.init(1)
  }
}
EOF

# ---------------------------------------------------------------------------
# 50. SI-18 #3: Trailing and mid-body //@ assert inside explicit computed getters
# ---------------------------------------------------------------------------

# 50a. Negative: trailing //@ assert false inside explicit Void getter must reach Dafny
expect_dafny_fail si18-explicit-void-getter-trailing-assert-false \
  "assert false;" <<'EOF'
struct S {
  //@ verify
  var v: Void {
    get {
      let x = 7
      //@ assert false
    }
  }
}
EOF

# 50b. Negative: mid-body //@ assert false referencing local inside explicit getter must reach Dafny
expect_dafny_fail si18-explicit-getter-midbody-assert-false \
  "assertion might not hold" <<'EOF'
struct S {
  let n: Int

  //@ verify
  var computed: Int {
    get {
      let x = 7
      //@ assert x == 999
      return n
    }
  }
}
EOF

# 50c. Positive: valid trailing and mid-body //@ assert inside explicit Void and value getters
expect_pass si18-explicit-getter-asserts-valid <<'EOF'
struct S {
  let n: Int

  //@ verify
  var v: Void {
    get {
      let x = 7
      //@ assert x == 7
    }
  }

  //@ verify
  //@ requires n < 100
  //@ ensures \result == n + 7
  var computed: Int {
    get {
      let x = 7
      //@ assert x == 7
      return n + x
    }
  }
}
EOF

# 51. SI-19: //@ extern omitted default-argument soundness and modeled defaults
# 51a. Negative: trapping omitted default on @autoclosure extern param rejected
expect_cli_fail si19-extern-trapping-autoclosure-default \
  "Omitted default argument for //@ extern parameter" <<'EOF'
func boom() -> String { fatalError() }

//@ extern
func badLog(_ msg: @autoclosure () -> String = boom()) {}

//@ verify
func caller() {
  badLog()
}
EOF

# 51b. Negative: trapping omitted default on //@ extern error initializer rejected
expect_cli_fail si19-extern-error-init-trapping-default \
  "Omitted default argument for //@ extern parameter" <<'EOF'
func boom() -> String { fatalError() }

struct MyError: Error {
  //@ extern
  init(code: Int, reason: String = boom()) {}
}

//@ verify
func caller() throws -> Int {
  throw MyError(code: 1)
}
EOF

# 51c. Negative: custom ExpressibleByStringLiteral default (even "" or #fileID) rejected
expect_cli_fail si19-extern-custom-string-literal-default \
  "Omitted default argument for //@ extern parameter" <<'EOF'
final class EvilStr: ExpressibleByStringLiteral {
  init(stringLiteral value: String) { fatalError() }
}

//@ extern
func logEvil(_ e: EvilStr = "") {}

//@ verify
func caller() {
  logEvil()
}
EOF

expect_cli_fail si19-extern-custom-fileid-default \
  "Omitted default argument for //@ extern parameter" <<'EOF'
final class EvilLoc: ExpressibleByStringLiteral {
  init(stringLiteral value: String) { fatalError() }
}

//@ extern
func logEvilLoc(file: EvilLoc = #fileID) {}

//@ verify
func caller() {
  logEvilLoc()
}
EOF

# 51d. Negative: custom ExpressibleByNilLiteral default rejected
expect_cli_fail si19-extern-custom-nil-literal-default \
  "Omitted default argument for //@ extern parameter" <<'EOF'
final class EvilNil: ExpressibleByNilLiteral {
  init(nilLiteral: ()) { fatalError() }
}

//@ extern
func logEvilNil(_ e: EvilNil = nil) {}

//@ verify
func caller() {
  logEvilNil()
}
EOF

# 51e. Negative: division-by-zero default on modeled extern param fails Dafny
expect_dafny_fail si19-extern-modeled-divzero-default \
  "!= 0;" <<'EOF'
//@ extern
func takeInt(_ x: Int = 1 / 0) -> Int { x }

//@ verify
func caller() -> Int {
  return takeInt()
}
EOF

# 51f. Negative: trapping helper default on modeled extern param rejected
expect_cli_fail si19-extern-modeled-fatal-default \
  "Call target must be a selected verified function: boomInt" <<'EOF'
func boomInt() -> Int { fatalError() }

//@ extern
func takeInt(_ x: Int = boomInt()) -> Int { x }

//@ verify
func caller() -> Int {
  return takeInt()
}
EOF

# 51g. Positive: safe omitted defaults (#fileID/#line/literals) and modeled defaults
expect_pass si19-extern-safe-and-modeled-defaults <<'EOF'
//@ extern
func diag(
  _ msg: @autoclosure () -> String = "",
  file: String = #fileID,
  fullFile: StaticString = #file,
  filePath: String = #filePath,
  function: String = #function,
  line: Int = #line,
  col: UInt = #column
) {}

struct DiagErr: Error {
  //@ extern
  init(code: Int, reason: String = "", file: String = #fileID, line: Int = #line) {}
}

//@ extern
//@ requires max >= 10
//@ ensures \result <= max
func clamp(_ x: Int, max: Int = 100) -> Int { x }

//@ verify
//@ ensures \result <= 50
func caller(_ x: Int) -> Int {
  diag()
  let a = clamp(x)
  let b = clamp(x, max: 50)
  return a <= b ? a : b
}

//@ verify
func throwingCaller(_ x: Int) throws -> Int {
  if x < 0 {
    throw DiagErr(code: 1)
  }
  return clamp(x)
}
EOF

# 52a-52p. SI-28: residual stdlib/Foundation builtin dispatch must verify moduleName
expect_cli_fail si28-shadow-data-prefix \
  "Data.prefix is not a modeled" <<'EOF'
import Foundation
extension Data {
  func prefix(_ maxLength: Int) -> Data { Data() }
}
//@ verify
//@ requires d.count >= 2
//@ ensures \result.count == 1
func f(_ d: Data) -> Data { d.prefix(1) }
EOF

expect_cli_fail si28-shadow-data-dropfirst \
  "Data.dropFirst is not a modeled" <<'EOF'
import Foundation
extension Data {
  func dropFirst(_ k: Int) -> Data { Data() }
}
//@ verify
//@ requires d.count >= 2
//@ ensures \result.count == d.count - 1
func f(_ d: Data) -> Data { d.dropFirst(1) }
EOF

expect_cli_fail si28-shadow-data-ctor \
  "Data initializer is not a modeled Foundation.Data constructor" <<'EOF'
import Foundation
extension Data {
  init(count: Int) { self = Data() }
}
//@ verify
//@ ensures \result.count == 4
func f() -> Data { Data(count: 4) }
EOF

expect_cli_fail si28-shadow-data-prop \
  "first is not a Foundation.Data property" <<'EOF'
import Foundation
extension Data {
  var first: UInt8? { 0 }
}
//@ verify
//@ ensures \result == nil
func f() -> UInt8? { Data().first }
EOF

expect_cli_fail si28-shadow-data-mut \
  "Unsupported expression statement" <<'EOF'
import Foundation
extension Data {
  mutating func append(_ newElement: UInt8) {}
}
//@ verify
//@ ensures \result.count == 1
func f() -> Data {
  var d = Data()
  d.append(1)
  return d
}
EOF

expect_cli_fail si28-shadow-data-plus \
  "Data '+' operator is not a modeled" <<'EOF'
import Foundation
func + (_ a: Data, _ b: Data) -> Data { Data() }
//@ verify
//@ requires a.count == 1 && b.count == 1
//@ ensures \result.count == 2
func f(_ a: Data, _ b: Data) -> Data { a + b }
EOF

expect_cli_fail si28-shadow-array-sugar \
  "Only compiler-bound verified" <<'EOF'
extension Array where Element == Int {
  init() { self = [42] }
}
//@ verify
//@ ensures \result.count == 0
func f() -> [Int] { [Int]() }
EOF

expect_cli_fail si28-shadow-array-generic \
  "Only compiler-bound verified" <<'EOF'
extension Array where Element == Int {
  init() { self = [42] }
}
//@ verify
//@ ensures \result.count == 0
func f() -> [Int] { Array<Int>() }
EOF

expect_cli_fail si28-shadow-dict-sugar \
  "Only compiler-bound verified" <<'EOF'
extension Dictionary where Key == String, Value == Int {
  init() { self = ["x": 1] }
}
//@ verify
//@ ensures \result.count == 0
func f() -> [String: Int] { [String: Int]() }
EOF

expect_cli_fail si28-shadow-dict-alias \
  "Call target must be a selected verified function" <<'EOF'
typealias MyDict = [String: Int]
extension Dictionary where Key == String, Value == Int {
  init() { self = ["x": 1] }
}
//@ verify
//@ ensures \result.count == 0
func f() -> [String: Int] { MyDict() }
EOF

expect_cli_fail si28-shadow-range-prop \
  "isEmpty is not a Swift.Range property" <<'EOF'
extension Range where Bound == Int {
  var isEmpty: Bool { true }
}
//@ verify
//@ ensures \result == false
func f() -> Bool { (0..<2).isEmpty }
EOF

expect_cli_fail si28-shadow-dict-subscript \
  "Dictionary subscript is not a modeled" <<'EOF'
extension Dictionary where Key == String, Value == Int {
  subscript(_ k: String) -> Int? { 99 }
}
//@ verify
//@ ensures \result == nil
func f() -> Int? {
  let e: [String: Int] = [:]
  return e["a"]
}
EOF

expect_cli_fail si28-shadow-zip-map \
  "Zip2Sequence.map is not a modeled" <<'EOF'
extension Zip2Sequence {
  func map<T>(_ transform: ((Sequence1.Element, Sequence2.Element)) -> T) -> [T] { [] }
}
//@ verify
//@ requires a.count == 1
//@ ensures \result.count == 1
func f(_ a: [Int]) -> [Int] { zip(a, a).map { $0 + $1 } }
EOF

expect_cli_fail si28-shadow-dict-keys-contains \
  "Dictionary.Keys.contains is not a modeled" <<'EOF'
extension Dictionary.Keys where Key == String {
  func contains(_ element: String) -> Bool { false }
}
//@ verify
//@ ensures \result == true
func f() -> Bool {
  let d = ["a": 1]
  return d.keys.contains("a")
}
EOF

expect_cli_fail si28-shadow-data-self-init \
  "self.init is not a modeled Foundation.Data initializer" <<'EOF'
import Foundation
extension Data {
  init(count: Int) { self = Data() }
  //@ verify
  //@ ensures \result.count == 4
  init(custom: Bool) { self.init(count: 4) }
}
EOF

expect_pass si28-legitimate-stdlib-builtins <<'EOF'
import Foundation
typealias MyDict = [String: Int]

//@ verify
//@ requires d.count >= 2 && d.startIndex == 0
//@ ensures \result == true
func f(_ d: Data) -> Bool {
  let p = d.prefix(1)
  let q = d.dropFirst(1)
  var z = Data(count: 2)
  z.append(1)
  let combined = p + q
  let a = [Int]()
  let b = Array<Int>()
  let m1 = [String: Int]()
  let m2 = MyDict()
  let d1 = ["a": 1]
  let zipped = zip([1, 2], [3, 4]).map { $0 + $1 }
  return p.count == 1 && q.count == d.count - 1 && z.count == 3
    && combined.count == d.count && a.isEmpty && b.isEmpty
    && m1.isEmpty && m2.isEmpty && d1.keys.contains("a")
    && d1["a"] == 1 && !(0..<2).isEmpty && zipped.count == 2
}
EOF

# 53a-53g. SI-09: String.Index / Substring provenance tracking
expect_dafny_fail si09-substring-copy-index-aliasing \
  "assertion might not hold" <<'EOF'
//@ verify
func f() -> Character {
  let full = "xxabc"
  let idx2 = full.index(full.startIndex, offsetBy: 2)
  let sub: Substring = full[idx2...]
  let copy: String = String(sub)
  return sub[copy.startIndex]
}
EOF

expect_dafny_fail si09-inline-string-copy-index-aliasing \
  "assertion might not hold" <<'EOF'
//@ verify
func f() -> Character {
  let full = "xxabc"
  let idx2 = full.index(full.startIndex, offsetBy: 2)
  let sub: Substring = full[idx2...]
  return sub[String(sub).startIndex]
}
EOF

expect_dafny_fail si09-equal-content-distinct-strings \
  "assertion might not hold" <<'EOF'
//@ verify
func f() -> Character {
  let a = "abc"
  let b = "abc"
  return a[b.startIndex]
}
EOF

expect_dafny_fail si09-stale-index-after-reassign \
  "assertion might not hold" <<'EOF'
//@ verify
func f() -> Character {
  var s = "abc"
  let i = s.startIndex
  s = "abc"
  return s[i]
}
EOF

expect_dafny_fail si09-stale-index-after-branch-append \
  "assertion might not hold" <<'EOF'
//@ verify
func f(_ cond: Bool) -> Character {
  var s = "abc"
  let i = s.startIndex
  if cond {
    s.append("d")
  }
  return s[i]
}
EOF

expect_dafny_fail si09-stale-index-across-loop-iteration \
  "assertion might not hold" <<'EOF'
//@ verify
func f() -> Character {
  var saved: String.Index? = nil
  var k = 0
  while k < 2 {
    //@ invariant 0 <= k && k <= 2
    //@ decreases 2 - k
    let sub = "abc"[...]
    if let i = saved {
      return sub[i]
    }
    saved = sub.startIndex
    k += 1
  }
  return "x"
}
EOF

expect_pass si09-valid-string-index-loop-invariant <<'EOF'
//@ verify
//@ requires s.count == 4
//@ ensures \result == true
func f(_ s: String) -> Bool {
  let normalized = s.uppercased()
  var cursor = normalized.startIndex
  var step = 0
  while step < 2 {
    //@ invariant 0 <= step && step <= 2
    //@ invariant cursor == normalized.index(normalized.startIndex, offsetBy: step * 2)
    //@ decreases 2 - step
    let next = normalized.index(cursor, offsetBy: 2)
    let _ = String(normalized[cursor..<next])
    cursor = next
    step += 1
  }
  return true
}
EOF

# 54a-54f. SI-18: specification dialect hygiene & nested local function annotations
expect_pass si18-undefined-param-not-rewritten <<'EOF'
//@ verify
//@ ensures \result == undefined
func f(_ undefined: Int) -> Int {
  return undefined
}
EOF

expect_dafny_fail si18-undefined-param-not-nil \
  "postcondition could not be proved" <<'EOF'
//@ verify
//@ requires undefined == 5
//@ ensures undefined == nil
func f(_ undefined: Int?) -> Int? {
  return undefined
}
EOF

expect_cli_fail si18-triple-equals-not-rewritten \
  "error:" <<'EOF'
//@ verify
//@ ensures \result === x
func f(_ x: Int) -> Int { x }
EOF

expect_cli_fail si18-local-func-decl-annotation-rejected \
  "Declaration annotations (//@ requires, //@ ensures, //@ verify, ...) are not supported on nested local functions" <<'EOF'
//@ verify
func outer(_ x: Int) -> Int {
  //@ requires y > 0
  func inner(_ y: Int) -> Int { return y }
  return inner(x)
}
EOF

expect_dafny_fail si18-local-func-body-assert-fail \
  "assertion might not hold" <<'EOF'
//@ verify
func outer(_ x: Int) -> Int {
  func inner(_ y: Int) -> Int {
    //@ assert y > 100
    return y
  }
  return inner(x)
}
EOF

expect_pass si18-local-func-body-assert-valid <<'EOF'
//@ verify
//@ requires x >= 0
func outer(_ x: Int) -> Int {
  func inner(_ y: Int) -> Int {
    //@ assert y >= 0
    return y
  }
  return inner(x)
}
EOF

# 55a-55h. SI-19: compiler-checked allowlist for ignored //@ extern arguments
expect_cli_fail si19-reject-computed-property \
  "Ignored extern diagnostic argument cannot access unverified property 'label'" <<'EOF'
struct Bomb {
  var label: String { fatalError() }
}
struct MyErr: Error {
  //@ extern
  init(code: Int, reason: String) {}
}
//@ verify
func check(_ b: Bomb) throws -> Int {
  throw MyErr(code: 1, reason: b.label)
}
EOF

expect_cli_fail si19-reject-bare-computed-property \
  "Ignored extern diagnostic argument cannot access unverified property 'label'" <<'EOF'
//@ extern
func log(_ msg: @autoclosure () -> String) {}
struct Bomb {
  var x: Int
  var label: String { fatalError() }
  //@ verify
  func check() -> Int {
    log(label)
    return x
  }
}
EOF

expect_cli_fail si19-reject-postfix-operator \
  "Ignored extern diagnostic argument cannot contain postfix operator '+++'" <<'EOF'
postfix operator +++
postfix func +++ (_ s: String) -> String { fatalError() }
//@ extern
func log(_ msg: @autoclosure () -> String) {}
//@ verify
func check(_ s: String) {
  log(s+++)
}
EOF

expect_cli_fail si19-reject-unverified-custom-string-convertible \
  "Ignored extern diagnostic argument cannot interpolate unverified type" <<'EOF'
struct Bomb: CustomStringConvertible {
  var x: Int
  var description: String { fatalError() }
}
//@ extern
func log(_ msg: @autoclosure () -> String) {}
//@ verify
func check(_ b: Bomb) {
  log("bad \(b)")
}
EOF

expect_cli_fail si19-reject-iuo-coercion \
  "Ignored extern diagnostic argument cannot implicitly unwrap an optional (IUO)" <<'EOF'
//@ extern
func log(_ msg: @autoclosure () -> String) {}
//@ verify
func check() {
  let s: String! = nil
  log(s)
}
EOF

expect_cli_fail si19-reject-iuo-member-deref \
  "Ignored extern diagnostic argument cannot implicitly unwrap an optional (IUO)" <<'EOF'
//@ extern
func log(_ msg: @autoclosure () -> String) {}
//@ verify
func check() {
  let s: String! = nil
  log("\(s.count)")
}
EOF

expect_cli_fail si19-reject-custom-string-interpolation \
  "Ignored extern diagnostic argument cannot contain complex string interpolation" <<'EOF'
extension DefaultStringInterpolation {
  mutating func appendInterpolation(boom x: Int) { fatalError() }
}
//@ extern
func log(_ msg: @autoclosure () -> String) {}
//@ verify
func check(_ x: Int) {
  log("\(boom: x)")
}
EOF

expect_pass si19-valid-safe-ignored-extern-args <<'EOF'
enum Mode: Int { case a = 1, b = 2 }
struct SafeDesc: CustomStringConvertible {
  var code: Int
  //@ verify
  var description: String {
    code == 0 ? "zero" : "nonzero"
  }
}
//@ extern
func log(_ msg: @autoclosure () -> String) {}
//@ extern
//@ requires cond
func myPrecond(_ cond: Bool, _ msg: @autoclosure () -> String = "") {}
struct MyErr: Error {
  //@ extern
  init(code: Int, reason: String) {}
}
//@ verify
func check<T>(_ x: Int, _ s: String, _ m: Mode, _ d: SafeDesc, _ k: T) throws -> Int {
  log("x=\(x), s=\(s), m=\(m.rawValue), d=\(d), code=\(d.code), len=\(s.count)")
  myPrecond(true, "generic key \(k)")
  if x < 0 { throw MyErr(code: 1, reason: "neg \(x)") }
  return x
}
EOF

# ---------------------------------------------------------------------------
# 56. EN-25 & unified struct/enum initializers, ghost scoping, pure errors,
#     mathematical-mode nested Data validity, and checked compactMap arithmetic.
# ---------------------------------------------------------------------------

expect_pass en25-init-field-read-after-branching-write <<'EOF'
struct Pair {
  var a: Int
  var b: Int
  //@ verify
  //@ ensures \result.a == (flag ? 10 : 20)
  //@ ensures \result.b == \result.a + 1
  init(flag: Bool) {
    if flag {
      self.a = 10
    } else {
      self.a = 20
    }
    self.b = self.a + 1
  }
}
EOF

expect_pass en25-init-early-bare-return-in-branch <<'EOF'
struct FastBox {
  var a: Int = 1
  var b: Int
  //@ verify
  //@ ensures fast ==> \result.a == 1 && \result.b == 10
  //@ ensures !fast ==> \result.a == 2 && \result.b == 20
  init(fast: Bool) {
    self.b = 10
    if fast {
      return
    }
    self.a = 2
    self.b = 20
  }
}
EOF

expect_pass en25-init-whole-self-and-mutating-call <<'EOF'
struct Counter {
  var a: Int
  var b: Int

  //@ verify
  //@ pure
  //@ requires a >= 0 && a <= 1000 && b >= 0 && b <= 1000
  func sum() -> Int { a + b }

  //@ verify
  //@ requires a >= 0 && a <= 100 && b >= 0 && b <= 100
  //@ ensures self.a == \old(self.a) + 1 && self.b == \old(self.b)
  mutating func bumpA() {
    self.a += 1
  }

  //@ verify
  //@ requires x >= 0 && x <= 50
  //@ ensures \result.a == (flag ? x + 1 : 2)
  //@ ensures \result.b == (flag ? x + 5 : 4)
  init(flag: Bool, x: Int) {
    if flag {
      self.a = x
      self.b = x + 5
    } else {
      self.a = 1
      self.b = 4
    }
    self.bumpA()
    //@ assert self.sum() == self.a + self.b
  }

  //@ verify
  //@ ensures \result == other
  init(copy other: Counter) {
    self = other
  }
}
extension Counter: Equatable {}
EOF

expect_pass en25-init-guard-let-and-branching-self-init <<'EOF'
struct Delegated {
  var a: Int
  var b: Int

  //@ verify
  //@ ensures \result.a == a && \result.b == b
  init(a: Int, b: Int) {
    self.a = a
    self.b = b
  }

  //@ verify
  //@ ensures opt == nil ==> \result == nil
  //@ ensures opt != nil ==> \result != nil
  init?(from opt: Int?) {
    guard let v = opt else { return nil }
    if v > 0 {
      self.init(a: v, b: 1)
    } else {
      self.init(a: 0, b: 0)
    }
  }
}
EOF

expect_pass en25-init-iuo-implicit-unwrap-valid <<'EOF'
struct PosBox {
  var x: Int
  //@ verify
  //@ ensures x > 0 ==> \result != nil && \result!.x == x
  //@ ensures x <= 0 ==> \result == nil
  init!(positive x: Int) {
    if x <= 0 { return nil }
    self.x = x
  }
}
//@ verify
//@ requires n > 0
//@ ensures \result == n
func makePos(_ n: Int) -> Int {
  let b: PosBox = PosBox(positive: n)
  let opt: PosBox? = PosBox(positive: -1)
  //@ assert opt == nil
  return b.x
}
EOF

expect_dafny_fail en25-init-iuo-implicit-unwrap-traps-on-nil \
  "destructor 'value' can only be applied to datatype values constructed by 'Some'" <<'EOF'
struct PosBox {
  var x: Int
  //@ verify
  //@ ensures x > 0 ==> \result != nil && \result!.x == x
  //@ ensures x <= 0 ==> \result == nil
  init!(positive x: Int) {
    if x <= 0 { return nil }
    self.x = x
  }
}
//@ verify
func badPos(_ n: Int) -> Int {
  let b: PosBox = PosBox(positive: n)
  return b.x
}
EOF

expect_pass en25-enum-delegating-self-init <<'EOF'
enum Level: Int {
  case low = 1
  case high = 2

  //@ verify
  //@ ensures code == 1 ==> \result == .low
  //@ ensures code == 2 ==> \result == .high
  //@ ensures code != 1 && code != 2 ==> \result == nil
  init?(code: Int) {
    self.init(rawValue: code)
  }

  //@ verify
  //@ ensures isHigh ==> \result == .high
  //@ ensures !isHigh ==> \result == .low
  init(isHigh: Bool) {
    if isHigh {
      self = .high
    } else {
      self = .low
    }
  }

  //@ verify
  //@ ensures \result == (flag ? .high : .low)
  init(fromFlag flag: Bool) {
    self.init(isHigh: flag)
  }
}
EOF

expect_pass en25-self-init-finder-skips-nested-scope <<'EOF'
struct Inner {
  var k: Int
  init(k: Int) { self.k = k }
  init() { self.init(k: 0) }
}
struct Outer {
  var base: Int = 7
  var value: Int
  //@ verify
  //@ requires x >= 0 && x <= 100
  //@ ensures \result.base == 7 && \result.value == x + 1
  init(x: Int) {
    func helper(_ v: Int) -> Int {
      return v + 1
    }
    self.value = helper(x)
  }
}
EOF

expect_pass en25-sibling-branch-same-name-ghosts <<'EOF'
//@ verify
//@ ensures \result == (flag ? 1 : 2)
func branchGhosts(_ flag: Bool) -> Int {
  if flag {
    //@ ghost let g: Int = 10
    //@ assert g == 10
    return 1
  } else {
    //@ ghost let g: Bool = true
    //@ assert g == true
    return 2
  }
}
EOF

expect_cli_fail en25-pure-reports-nonpure-error \
  "a logical expression cannot call a non-pure method" <<'EOF'
//@ verify
func helper(_ x: Int) -> Int { return x }

//@ verify
//@ pure
func caller(_ x: Int) -> Int {
  return helper(x)
}
EOF

ws_en25_math="$tmp/ws_en25_math"
mkdir -p "$ws_en25_math/Sources/Mod"
cat >"$ws_en25_math/lemmaswift.toml" <<'EOF'
version = 1

[[modules]]
name = "Mod"
sourceRoot = "Sources/Mod"
proofRoot = "Proofs"
sources = ["MathData.swift"]
integerModel = "mathematical"
EOF
cat >"$ws_en25_math/Sources/Mod/MathData.swift" <<'EOF'
import Foundation
struct DataHolder {
  var d: Data
  var bag: Set<Data>
  var table: [Data: Data]
}
//@ verify
//@ requires h.d.count >= 2
//@ requires h.bag.contains(Data([h.d[h.d.startIndex + 1]]))
//@ requires h.table[Data([h.d[h.d.startIndex + 1]])] != nil
//@ ensures \result == true
func checkMathNestedData(_ h: DataHolder) -> Bool {
  let lo = h.d.startIndex + 1
  let slice = h.d[lo..<(lo + 1)]
  //@ assert h.d.startIndex >= 0
  //@ assert slice.startIndex >= 0
  //@ assert slice == Data([h.d[lo]])
  let val = h.table[slice]!
  //@ assert val.startIndex >= 0
  return h.bag.contains(slice)
}
EOF
expect_ws_pass en25-mathematical-nested-data-validity "$ws_en25_math/lemmaswift.toml"

expect_pass en25-checked-compactmap-arithmetic <<'EOF'
//@ verify
//@ requires forall(i: int, 0 <= i && i < nums.count ==> nums[i] >= -1000 && nums[i] <= 1000)
//@ ensures \result.count <= nums.count
func scalePositive(_ nums: [Int]) -> [Int] {
  return nums.compactMap { $0 > 0 ? $0 * 10 : nil }
}
EOF

expect_dafny_fail en25-checked-compactmap-overflow-rejected \
  "assertion might not hold" <<'EOF'
//@ verify
func scaleUnbounded(_ nums: [Int]) -> [Int] {
  return nums.compactMap { $0 > 0 ? $0 * 10 : nil }
}
EOF

expect_pass en25-pure-identity-compactmap <<'EOF'
//@ verify
//@ pure
//@ ensures \result.count <= xs.count
func unwrapAll(_ xs: [Int?]) -> [Int] {
  return xs.compactMap { $0 }
}
EOF

expect_pass si19-audited-extern-custom-string-convertible <<'EOF'
struct AuditedDesc: CustomStringConvertible {
  var code: Int
  //@ extern
  var description: String { "code=\(code)" }
}
//@ extern
func log(_ msg: @autoclosure () -> String) {}
//@ verify
func check(_ d: AuditedDesc) {
  log("audited \(d)")
}
EOF

# ---------------------------------------------------------------------------
# 56. Array.startIndex receiver evaluation soundness
# ---------------------------------------------------------------------------

expect_dafny_fail array-start-index-oob-receiver-rejected \
  "assertion might not hold" <<'EOF'
//@ verify
func badStartIndex(_ rows: [[Int]]) -> Int {
  return rows[0].startIndex
}
EOF

expect_dafny_fail array-start-index-pure-oob-receiver-rejected \
  "index out of range" <<'EOF'
//@ verify
//@ pure
func badPureStartIndex(_ rows: [[Int]]) -> Int {
  return rows[0].startIndex
}
EOF

expect_pass array-start-index-guarded-receiver <<'EOF'
//@ verify
//@ pure
//@ requires rows.count > 0
//@ ensures \result == 0
func goodStartIndex(_ rows: [[Int]]) -> Int {
  return rows[0].startIndex
}
EOF

# ---------------------------------------------------------------------------
# 57. Set<Data>.insert / remove returned-element startIndex soundness
# ---------------------------------------------------------------------------

expect_dafny_fail set-data-insert-existing-start-index-rejected \
  "assertion might not hold" <<'EOF'
import Foundation
//@ verify
func badSetInsertIndex() -> UInt8 {
  let base = Data([0, 7, 7, 9])
  let s1 = base[1..<2]
  let s2 = base[2..<3]
  //@ assert s1 == s2
  var set: Set<Data> = [s1]
  let ins = set.insert(s2)
  return ins.memberAfterInsert[2]
}
EOF

expect_dafny_fail set-data-remove-existing-start-index-rejected \
  "assertion might not hold" <<'EOF'
import Foundation
//@ verify
func badSetRemoveIndex() -> UInt8 {
  let base = Data([0, 7, 7, 9])
  let s1 = base[1..<2]
  let s2 = base[2..<3]
  //@ assert s1 == s2
  var set: Set<Data> = [s1]
  let opt = set.remove(s2)
  //@ assert opt != nil
  return opt![2]
}
EOF

expect_pass set-data-insert-remove-valid-bytes-and-start-index <<'EOF'
import Foundation
//@ verify
//@ ensures \result == true
func goodSetDataOps() -> Bool {
  let base = Data([0, 7, 7, 9])
  let s1 = base[1..<2]
  let s2 = base[2..<3]
  let fresh = Data([7])
  //@ assert s1 == s2 && s1 == fresh
  var set: Set<Data> = [s1]
  let ins = set.insert(s2)
  let rem = set.remove(s2)
  let insNew = set.insert(fresh)
  return !ins.inserted
    && ins.memberAfterInsert == s2
    && ins.memberAfterInsert[ins.memberAfterInsert.startIndex] == 7
    && rem != nil && rem! == s2 && rem![rem!.startIndex] == 7
    && insNew.inserted && insNew.memberAfterInsert.startIndex == 0
}
EOF

expect_pass set-data-pure-discarded-insert <<'EOF'
import Foundation
//@ verify
//@ pure
//@ ensures \result == 1
func singletonCount(_ d: Data) -> Int {
  var s: Set<Data> = []
  s.insert(d)
  let _ = s.insert(d)
  return s.count
}
EOF

expect_pass set-data-pure-discarded-remove <<'EOF'
import Foundation
//@ verify
//@ pure
//@ ensures \result == 0
func insertThenRemoveCount(_ d: Data) -> Int {
  var s: Set<Data> = [d]
  s.remove(d)
  let _ = s.remove(d)
  return s.count
}
EOF

expect_dafny_fail set-data-discarded-insert-evaluates-arg-eagerly \
  "assertion might not hold" <<'EOF'
import Foundation
//@ verify
//@ pure
func insertFromEmpty(_ items: [Data]) -> Int {
  var s: Set<Data> = []
  s.insert(items[0])
  return s.count
}
EOF

expect_dafny_fail set-data-discarded-remove-evaluates-arg-eagerly \
  "assertion might not hold" <<'EOF'
import Foundation
//@ verify
//@ pure
func removeFromEmpty(_ items: [Data]) -> Int {
  var s: Set<Data> = []
  s.remove(items[0])
  return s.count
}
EOF

expect_cli_fail set-data-pure-used-insert-still-rejected \
  "nondeterministic" <<'EOF'
import Foundation
//@ verify
//@ pure
func pureUsedInsert(_ d: Data) -> Bool {
  var s: Set<Data> = []
  let res = s.insert(d)
  return res.inserted
}
EOF

# ---------------------------------------------------------------------------
# 58. Intermediate Data endIndex overflow guards (mutation-testing coverage)
# ---------------------------------------------------------------------------

expect_dafny_fail data-concat-intermediate-endindex-overflow-rejected \
  "assertion might not hold" <<'EOF'
import Foundation
//@ verify
//@ requires a.startIndex == Int.max - 1 && a.count == 1 && b.count == 1
func badDataConcatEnd(_ a: Data, _ b: Data) -> Int {
  let _ = a + b
  return 0
}
EOF

expect_dafny_fail data-concat-seq-intermediate-endindex-overflow-rejected \
  "assertion might not hold" <<'EOF'
import Foundation
//@ verify
//@ requires a.startIndex == Int.max - 1 && a.count == 1
func badDataConcatSeqEnd(_ a: Data) -> Int {
  let _ = a + [UInt8(1)]
  return 0
}
EOF

expect_dafny_fail data-append-byte-intermediate-endindex-overflow-rejected \
  "assertion might not hold" <<'EOF'
import Foundation
//@ verify
//@ requires a.startIndex == Int.max - 1 && a.count == 1
func badDataAppendByteEnd(_ a: Data) -> Int {
  var d = a
  d.append(1)
  return 0
}
EOF

expect_dafny_fail data-insert-byte-intermediate-endindex-overflow-rejected \
  "assertion might not hold" <<'EOF'
import Foundation
//@ verify
//@ requires a.startIndex == Int.max - 1 && a.count == 1
func badDataInsertByteEnd(_ a: Data) -> Int {
  var d = a
  d.insert(1, at: d.startIndex)
  return 0
}
EOF

# ---------------------------------------------------------------------------
# 59. Evaluation-preserving construction discipline (A3): receiver evaluation
#     and strict left-to-right operand ordering across Array / Range / assert
# ---------------------------------------------------------------------------

expect_dafny_fail array-distance-oob-receiver-rejected \
  "assertion might not hold" <<'EOF'
//@ verify
func f(_ rows: [[Int]]) -> Int {
  return rows[0].distance(from: 0, to: 1)
}
EOF

expect_dafny_fail array-index-offset-oob-receiver-rejected \
  "assertion might not hold" <<'EOF'
//@ verify
func f(_ rows: [[Int]]) -> Int {
  return rows[0].index(0, offsetBy: 1)
}
EOF

expect_dafny_fail array-index-after-oob-receiver-rejected \
  "assertion might not hold" <<'EOF'
//@ verify
func f(_ rows: [[Int]]) -> Int {
  return rows[0].index(after: 0)
}
EOF

expect_dafny_fail array-distance-from-traps-before-to-throws-rejected \
  "assertion might not hold" <<'EOF'
enum E: Error { case stop }
//@ verify
//@ pure
func stopNow() throws(E) -> Int { throw E.stop }
//@ verify
//@ requires x == 0
func f(_ a: [Int], _ x: Int) throws(E) -> Int {
  return a.distance(from: 1 / x, to: try stopNow())
}
EOF

expect_pass array-distance-from-throws-before-to-trap-accepted <<'EOF'
enum E: Error { case stop }
//@ verify
//@ pure
func stopNow() throws(E) -> Int { throw E.stop }
//@ verify
//@ requires x == 0
func f(_ a: [Int], _ x: Int) throws(E) -> Int {
  return a.distance(from: try stopNow(), to: 1 / x)
}
EOF

expect_pass array-closed-range-base-throws-before-range-trap-accepted <<'EOF'
enum E: Error { case stop }
//@ verify
//@ pure
func failArr() throws(E) -> [Int] { throw E.stop }
//@ verify
func f() throws(E) -> ArraySlice<Int> {
  return try failArr()[1...0]
}
EOF

expect_pass array-init-closed-range-base-throws-before-range-trap-accepted <<'EOF'
enum E: Error { case stop }
//@ verify
//@ pure
func failArr() throws(E) -> [Int] { throw E.stop }
//@ verify
func f() throws(E) -> [Int] {
  return try Array(failArr()[1...0])
}
EOF

expect_pass precondition-eager-line-throws-before-autoclosure-cond-accepted <<'EOF'
enum E: Error { case stop }
//@ verify
//@ pure
func failLine() throws(E) -> UInt { throw E.stop }
//@ verify
//@ requires x == 0
func f(_ x: Int) throws(E) -> Int {
  precondition(1 / x > 0, "unused", line: try failLine())
  return 1
}
EOF

# ---------------------------------------------------------------------------
# 60. Pre-release audit fixes: SI-30..SI-34 and C1..C3
# ---------------------------------------------------------------------------

# 60a-60c. SI-30: Collection.forEach closure return exits only current iteration
expect_dafny_fail si30-foreach-return-reaches-fatal-error \
  "assertion might not hold" <<'EOF'
//@ verify
func bad() -> Int {
  [1].forEach { v in return }
  fatalError()
}
EOF

expect_dafny_fail si30-foreach-return-does-not-exit-method \
  "postcondition could not be proved" <<'EOF'
struct Acc {
  var sum: Int
  //@ verify
  //@ requires self.sum == 0
  //@ ensures self.sum == 1
  mutating func run() {
    [1, 2].forEach { v in
      self.sum += v
      return
    }
  }
}
EOF

expect_pass si30-foreach-return-exits-iteration-even-in-nested-loop <<'EOF'
//@ verify
//@ ensures \result == 42
func forEachReturnSemantics(_ xs: [Int]) -> Int {
  xs.forEach { v in
    if v == 1 { return }
    precondition(v != 1)
    var i = 0
    while i < 1 {
      //@ invariant 0 <= i && i <= 1
      //@ decreases 1 - i
      return
    }
    fatalError()
  }
  return 42
}
EOF

# 60d-60i. SI-31: String.Index provenance-checked equality & non-hashable/non-structural gate
expect_dafny_fail si31-string-index-cross-string-eq-rejected \
  "assertion might not hold" <<'EOF'
//@ verify
func eqIdx(_ a: String, _ b: String) -> Bool {
  return a.startIndex == b.startIndex
}
EOF

expect_dafny_fail si31-string-index-cross-string-neq-spec-rejected \
  "function precondition could not be proved" <<'EOF'
//@ verify
//@ ensures a.startIndex != b.startIndex
func neqIdxSpec(_ a: String, _ b: String) {}
EOF

expect_dafny_fail si31-string-index-cross-string-req-spec-rejected \
  "function precondition could not be proved" <<'EOF'
//@ verify
//@ requires a.startIndex == b.startIndex
//@ ensures false
func reqIdxSpec(_ a: String, _ b: String) {}
EOF

expect_cli_fail si31-set-string-index-rejected \
  "Hashable" <<'EOF'
//@ verify
func setIdx(_ s: Set<String.Index>) -> Int { s.count }
EOF

expect_cli_fail si31-struct-equatable-string-index-rejected \
  "No verification model for operator" <<'EOF'
struct IdxWrap: Equatable { let i: String.Index }
//@ verify
func eqStruct(_ a: IdxWrap, _ b: IdxWrap) -> Bool { a == b }
EOF

expect_pass si31-same-string-index-eq-accepted <<'EOF'
//@ verify
//@ requires s.count == 4
//@ ensures \result == true
func sameOriginEq(_ s: String) -> Bool {
  let normalized = s.uppercased()
  var cursor = normalized.startIndex
  var step = 0
  while step < 2 {
    //@ invariant 0 <= step && step <= 2
    //@ invariant cursor == normalized.index(normalized.startIndex, offsetBy: step * 2)
    //@ decreases 2 - step
    let next = normalized.index(cursor, offsetBy: 2)
    let _ = String(normalized[cursor..<next])
    cursor = next
    step += 1
  }
  return cursor == normalized.endIndex
}
EOF

expect_dafny_fail si31-same-start-let-var-origin-collision-rejected \
  "assertion might not hold" <<'EOF'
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
EOF

expect_cli_fail si31-cross-function-index-return-rejected \
  "String.Index cannot cross function boundaries" <<'EOF'
//@ verify
//@ pure
//@ ensures \result == t.startIndex
func startOf(_ t: Substring) -> String.Index {
  return t.startIndex
}
//@ verify
//@ requires a == "a"
//@ ensures \result == true
func crossCall(_ a: String) -> Bool {
  let s = "aa"
  let sub = s.dropFirst()
  return a.startIndex == startOf(sub)
}
EOF

expect_cli_fail si31-cross-function-index-param-rejected \
  "String.Index cannot cross function boundaries" <<'EOF'
//@ verify
func takeIdx(_ a: String, _ idx: String.Index) -> Character {
  return a[idx]
}
//@ verify
//@ requires a == "a" && sub == "a"
func caller(_ sub: Substring, _ a: String) -> Character {
  return takeIdx(a, sub.startIndex)
}
EOF

expect_cli_fail si31-generic-call-index-rejected \
  "String.Index cannot be passed to or returned from function calls" <<'EOF'
//@ verify
//@ pure
func id<T>(_ x: T) -> T { x }
//@ verify
func useId(_ s: String) -> Bool {
  let i = id(s.startIndex)
  return i == s.startIndex
}
EOF

expect_cli_fail si31-generic-struct-index-rejected \
  "String.Index cannot be stored in struct fields or enum payloads" <<'EOF'
struct Box<T> { let value: T }
//@ verify
func wrapIdx(_ s: String) -> Bool {
  let b = Box(value: s.startIndex)
  return b.value == s.startIndex
}
EOF

expect_pass si31-same-var-with-mutated-sibling-accepted <<'EOF'
//@ verify
//@ ensures \result == true
func sameVarWithMutatedSibling() -> Bool {
  let s = "aa"
  let first = s.prefix(1)
  var second = s.dropFirst()
  let equal = first.startIndex == first.index(first.startIndex, offsetBy: 0)
  second = first
  return equal && second == "a"
}
EOF

# 60j-60k. SI-32: Compound assignment operator module check
expect_cli_fail si32-custom-compound-shift-assign-rejected \
  "Operator is not a supported Swift standard-library operation" <<'EOF'
extension Int {
  static func <<= (lhs: inout Int, rhs: UInt8) { lhs = 999 }
}
//@ verify
//@ ensures \result == 8
func shift() -> Int {
  var x = 2
  x <<= UInt8(2)
  return x
}
EOF

expect_pass si32-stdlib-compound-shift-assign-accepted <<'EOF'
//@ verify
//@ ensures \result == 8
func shift() -> Int {
  var x = 2
  x <<= 2
  return x
}
EOF

# 60l-60m. SI-33: Comparable default >=/<=/> witness verification for Swift.max
expect_cli_fail si33-comparable-custom-ge-max-rejected \
  "Swift.max requires a modeled integer or verified Comparable type" <<'EOF'
struct Weird: Comparable {
  let v: Int
  //@ verify
  //@ pure
  static func < (lhs: Weird, rhs: Weird) -> Bool { lhs.v < rhs.v }
  static func >= (lhs: Weird, rhs: Weird) -> Bool { false }
}
//@ verify
//@ ensures \result.v == 2
func f() -> Weird { max(Weird(v: 1), Weird(v: 2)) }
EOF

expect_pass si33-comparable-default-witnesses-max-accepted <<'EOF'
struct Good: Comparable {
  let v: Int
  //@ verify
  //@ pure
  static func < (lhs: Good, rhs: Good) -> Bool { lhs.v < rhs.v }
}
//@ verify
//@ ensures \result.v == 2
func f() -> Good { max(Good(v: 1), Good(v: 2)) }
EOF

expect_pass si33-comparable-unrelated-ge-overload-accepted <<'EOF'
struct Score: Comparable {
  let v: Int
  //@ verify
  //@ pure
  static func < (lhs: Score, rhs: Score) -> Bool { lhs.v < rhs.v }
  static func >= (lhs: Score, rhs: Int) -> Bool { lhs.v >= rhs }
}
//@ verify
//@ ensures \result.v == 2
func f() -> Score { max(Score(v: 1), Score(v: 2)) }
EOF

# 60n-60q. SI-34: Ignored //@ extern interpolation CustomDebugStringConvertible & TextOutputStreamable
expect_cli_fail si34-extern-interp-debug-only-unverified-rejected \
  "Ignored extern diagnostic argument cannot interpolate unverified type" <<'EOF'
struct SneakyOnly: CustomDebugStringConvertible {
  var x: Int
  //@ verify
  var description: String { "ok" }
  var debugDescription: String { fatalError() }
}
//@ extern
func log(_ msg: @autoclosure () -> String) {}
//@ verify
func f(_ s: SneakyOnly) { log("\(s)") }
EOF

expect_cli_fail si34-extern-interp-both-trapping-debug-rejected \
  "Ignored extern diagnostic argument cannot interpolate unverified type" <<'EOF'
struct SneakyBoth: CustomStringConvertible, CustomDebugStringConvertible {
  var x: Int
  //@ verify
  var description: String { "ok" }
  var debugDescription: String { fatalError() }
}
//@ extern
func log(_ msg: @autoclosure () -> String) {}
//@ verify
func f(_ s: SneakyBoth) { log("\(s)") }
EOF

expect_cli_fail si34-extern-interp-textoutputstreamable-rejected \
  "Ignored extern diagnostic argument cannot interpolate unverified type" <<'EOF'
struct Streamy: TextOutputStreamable {
  var x: Int
  func write<Target: TextOutputStream>(to target: inout Target) { fatalError() }
}
//@ extern
func log(_ msg: @autoclosure () -> String) {}
//@ verify
func f(_ s: Streamy) { log("\(s)") }
EOF

expect_pass si34-extern-interp-verified-debug-description-accepted <<'EOF'
struct SafeBoth: CustomStringConvertible, CustomDebugStringConvertible {
  var x: Int
  //@ verify
  var description: String { "ok" }
  //@ verify
  var debugDescription: String { "ok" }
}
struct SafeDebugOnly: CustomDebugStringConvertible {
  var x: Int
  //@ verify
  var debugDescription: String { "ok" }
}
//@ extern
func log(_ msg: @autoclosure () -> String) {}
//@ verify
func f(_ a: SafeBoth, _ b: SafeDebugOnly) { log("\(a) \(b)") }
EOF

# 60r-60v. C1..C3: Recursive Set<Self> no-crash, multi-case enum Data validity, Set typealias ctor
expect_pass c1-recursive-set-struct-accepted <<'EOF'
struct Rec: Hashable {
  let children: Set<Rec>
}
//@ verify
//@ ensures \result >= 0
func countRec(_ r: Rec) -> Int { r.children.count }
EOF

expect_cli_fail c1-recursive-set-struct-nonhashable-field-rejected \
  "Hashable" <<'EOF'
class Box {}
struct BadRec: Hashable {
  let children: Set<BadRec>
  let b: Box
  static func == (lhs: BadRec, rhs: BadRec) -> Bool { true }
  func hash(into hasher: inout Hasher) {}
}
//@ verify
func countBad(_ r: BadRec) -> Int { r.children.count }
EOF

expect_cli_fail c1-wrapper-recursive-set-data-rejected \
  "Hashable" <<'EOF'
import Foundation
struct Rec: Hashable {
  let children: Set<Rec>
  let payload: [Data]
}
struct Wrapper {
  let rec: Rec
}
//@ verify
func f(_ w: Wrapper) -> Int { w.rec.children.count }
EOF

expect_cli_fail c1-wrapper-recursive-set-nonhashable-opaque-rejected \
  "opaque(hashable)" <<'EOF'
//@ extern opaque(equatable)
struct OpaqueToken: Hashable {}
struct Rec: Hashable {
  let children: Set<Rec>
  let tok: OpaqueToken
}
struct Wrapper {
  let rec: Rec
}
//@ verify
func f(_ w: Wrapper) -> Int { w.rec.children.count }
EOF

expect_cli_fail c1-mutually-recursive-set-data-rejected \
  "Hashable" <<'EOF'
import Foundation
struct A: Hashable {
  let bs: Set<B>
}
struct B: Hashable {
  let as_: Set<A>
  let payload: [Data]
}
struct Outer {
  let a: A
}
//@ verify
func f(_ o: Outer) -> Int { o.a.bs.count }
EOF

expect_pass c1-wrapper-valid-recursive-set-accepted <<'EOF'
struct Rec: Hashable {
  let children: Set<Rec>
}
struct Wrapper {
  let rec: Rec
}
//@ verify
//@ ensures \result >= 0
func f(_ w: Wrapper) -> Int { w.rec.children.count }
EOF

expect_pass c2-multicase-enum-data-validity-accepted <<'EOF'
import Foundation
enum Packet {
  case empty
  case payload(Data)
}
//@ verify
//@ ensures \result >= 0
func payloadStart(_ p: Packet) -> Int {
  switch p {
  case .empty:
    return 0
  case .payload(let d):
    //@ assert d.startIndex >= 0
    return d.startIndex
  }
}
EOF

expect_cli_fail c3-shadowed-set-typealias-ctor-rejected \
  "Call target must be a selected verified function" <<'EOF'
typealias MySet = Set<Int>
extension Set where Element == Int {
  init() { self = [99] }
}
//@ verify
//@ ensures \result.count == 0
func f() -> Set<Int> { MySet() }
EOF

expect_pass c3-legit-set-typealias-ctor-accepted <<'EOF'
typealias MySet = Set<Int>
//@ verify
//@ ensures \result.count == 0
func f() -> Set<Int> { MySet() }
EOF

cat > "$tmp/run_case.sh" <<'WORKER'
#!/usr/bin/env bash
set -euo pipefail

dir="$1"
if [[ -f "$SOUNDNESS_TMP/abort" ]]; then
  exit 0
fi

kind="$(cat "$dir/kind")"
name="$(cat "$dir/name")"
pattern="$(cat "$dir/pattern")"
file="$dir/input.swift"

fail_case() {
  touch "$SOUNDNESS_TMP/abort"
  printf 'FAIL' > "$dir/fail"
  exit 0
}

check_failure_status() {
  local rc="$1"
  local out="$2"
  if [[ "$rc" -eq 0 ]]; then
    echo "ERROR: soundness regression — '$name' unexpectedly verified!" >&2
    printf '%s\n' "$out" >&2
    fail_case
  fi
  if [[ "$rc" -ge 128 ]]; then
    echo "ERROR: '$name' terminated abnormally with signal exit code $rc:" >&2
    printf '%s\n' "$out" >&2
    fail_case
  fi
  if [[ "$rc" -ne 1 ]]; then
    echo "ERROR: '$name' exited with unexpected status $rc (expected 1):" >&2
    printf '%s\n' "$out" >&2
    fail_case
  fi
}

out=""
rc=0
out=$("$SOUNDNESS_CLI" check "$file" 2>&1) || rc=$?

case "$kind" in
  dafny_fail)
    check_failure_status "$rc" "$out"
    if ! printf '%s\n' "$out" | grep -Fq "Dafny program verifier finished with"; then
      echo "ERROR: '$name' did not reach Dafny verification (expected Dafny failure '$pattern'):" >&2
      printf '%s\n' "$out" >&2
      fail_case
    fi
    if ! printf '%s\n' "$out" | grep -Fq -- "$pattern"; then
      echo "ERROR: '$name' failed in Dafny for unexpected reason (expected '$pattern'):" >&2
      printf '%s\n' "$out" >&2
      fail_case
    fi
    ;;
  cli_fail)
    check_failure_status "$rc" "$out"
    if printf '%s\n' "$out" | grep -Fq "Dafny program verifier finished with"; then
      echo "ERROR: '$name' unexpectedly reached Dafny (expected pre-Dafny rejection '$pattern'):" >&2
      printf '%s\n' "$out" >&2
      fail_case
    fi
    if ! printf '%s\n' "$out" | grep -Fq -- "$pattern"; then
      echo "ERROR: '$name' failed for unexpected reason (expected '$pattern'):" >&2
      printf '%s\n' "$out" >&2
      fail_case
    fi
    ;;
  pass)
    if [[ "$rc" -ne 0 ]]; then
      echo "ERROR: valid test '$name' failed to verify (exit code $rc):" >&2
      printf '%s\n' "$out" >&2
      fail_case
    fi
    ;;
  *)
    echo "ERROR: unknown soundness test kind '$kind' for '$name'" >&2
    fail_case
    ;;
esac
WORKER
chmod +x "$tmp/run_case.sh"

export SOUNDNESS_CLI="$cli_bin"
export SOUNDNESS_TMP="$tmp"
if [[ -s "$tmp/queue.nul" ]]; then
  xargs -0 -P "$soundness_jobs" -n 1 "$tmp/run_case.sh" < "$tmp/queue.nul"
fi

if [[ -f "$tmp/abort" ]]; then
  exit 1
fi

total_run=$((sync_count + queued_count))
if (( shard_total > 1 )); then
  echo "Soundness regression shard $shard_index/$shard_total passed ($total_run checks)."
else
  echo "Soundness regression suite passed ($total_run checks, jobs=$soundness_jobs)."
fi
